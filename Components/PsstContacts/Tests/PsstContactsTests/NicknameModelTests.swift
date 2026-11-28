// PSST (L2-F): codec round trips, the merge rule and name resolution precedence.
import Foundation
@testable import PsstContacts
import Testing

let jan = "@jan:psst.pro"
let eva = "@eva:psst.pro"

func map(_ pairs: [(String, String?, UInt64)]) -> PsstNicknameMap {
    PsstNicknameMap(entries: Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, PsstNicknameEntry(name: $0.1, timestamp: $0.2)) }))
}

@Suite struct CodecTests {
    @Test func messageContentRoundTrip() throws {
        let original = map([(jan, "Janko", 1000), (eva, nil, 2000)])
        let json = PsstNicknameCodec.messageContentJSON(original)
        #expect(PsstNicknameCodec.decode(json) == original)

        let object = try #require(PsstJSON.object(json))
        #expect(object["msgtype"] as? String == "m.notice")
        #expect((object["body"] as? String)?.isEmpty == false)
        let payload = try #require(object[PsstContactsEventType.nicknamesField] as? [String: Any])
        #expect(payload["version"] as? Int == 1)
        #expect((payload["updated_ts"] as? NSNumber)?.uint64Value == 2000)
        let names = try #require(payload["names"] as? [String: [String: Any]])
        #expect(names[jan]?["name"] as? String == "Janko")
        #expect(names[eva]?["name"] == nil) // tombstone: restored
    }

    @Test func decodesTheWholeEventFromTheTimeline() {
        let content = PsstNicknameCodec.messageContentJSON(map([(jan, "Janko", 5)]))
        let event = #"{"type":"m.room.message","sender":"@me:psst.pro","event_id":"$x","content":\#(content)}"#
        #expect(PsstNicknameCodec.decode(event, ownUserID: "@me:psst.pro")?.nickname(for: jan) == "Janko")
        // Somebody else wrote into the room: ignored.
        #expect(PsstNicknameCodec.decode(event, ownUserID: "@mallory:psst.pro") == nil)
        // Other event types are ignored.
        let reaction = #"{"type":"m.reaction","sender":"@me:psst.pro","content":\#(content)}"#
        #expect(PsstNicknameCodec.decode(reaction) == nil)
    }

    @Test func acceptsThePlainStringForm() {
        let json = #"{"msgtype":"m.notice","body":"x","eu.macet.psst.nicknames":{"version":1,"names":{"@jan:psst.pro":"  Janko  "},"updated_ts":77}}"#
        let decoded = PsstNicknameCodec.decode(json)
        #expect(decoded?.entries[jan] == PsstNicknameEntry(name: "Janko", timestamp: 77))
    }

    @Test func ignoresGarbage() {
        #expect(PsstNicknameCodec.decode(nil) == nil)
        #expect(PsstNicknameCodec.decode("not json") == nil)
        #expect(PsstNicknameCodec.decode(#"{"msgtype":"m.text","body":"hi"}"#) == nil)
        let badIDs = #"{"eu.macet.psst.nicknames":{"names":{"jan":"X","@ok:psst.pro":"Ok"}}}"#
        #expect(PsstNicknameCodec.decode(badIDs)?.names == ["@ok:psst.pro": "Ok"])
    }

    @Test func pointerRoundTrip() {
        let record = PsstPrivateStoreRecord(roomID: "!abc:psst.pro", createdTimestamp: 42)
        #expect(PsstPrivateStoreRecord.decode(record.encoded()) == record)
        #expect(PsstPrivateStoreRecord.decode(#"{"room_id":"nope"}"#) == nil)
        #expect(PsstPrivateStoreRecord.decode(#"{"version":1,"room_id":"!a:psst.pro"}"#)?.createdTimestamp == 0)
    }

    @Test func localCopyRoundTrip() {
        let copy = PsstNicknameLocalCopy(map: map([(jan, "Janko", 1), (eva, nil, 2)]), needsPublish: true, roomID: "!r:psst.pro")
        #expect(PsstNicknameLocalCopy.decode(copy.encoded()) == copy)
    }
}

@Suite struct MergeTests {
    @Test func newerEntryWinsPerContact() {
        let a = map([(jan, "Janko", 10), (eva, "Evka", 1)])
        let b = map([(jan, "Jano", 5), (eva, "Evička", 20)])
        let merged = a.merged(with: b)
        #expect(merged.names == [jan: "Janko", eva: "Evička"])
    }

    @Test func mergeIsCommutativeAssociativeIdempotent() {
        let a = map([(jan, "A", 3), (eva, nil, 9)])
        let b = map([(jan, "B", 3), (eva, "E", 8)])
        let c = map([("@x:psst.pro", "X", 1), (jan, nil, 2)])
        #expect(a.merged(with: b) == b.merged(with: a))
        #expect(a.merged(with: b).merged(with: c) == a.merged(with: b.merged(with: c)))
        #expect(a.merged(with: a) == a)
        // Equal timestamps: the deterministic tie-break picks the same entry everywhere.
        #expect(a.merged(with: b).nickname(for: jan) == "B")
    }

    @Test func restoreWinsOverAnOlderName() {
        let phone = map([(jan, nil, 50)]) // restored later
        let tablet = map([(jan, "Janko", 40)])
        #expect(phone.merged(with: tablet).nickname(for: jan) == nil)
        #expect(tablet.merged(with: phone).nickname(for: jan) == nil)
    }

    @Test func localEditBeatsWhatIsKnownEvenWithASkewedClock() {
        var m = map([(jan, "Janko", 1_000)])
        m.set("Jano", for: jan, at: 10) // the clock is behind
        #expect(m.entries[jan]?.timestamp == 1_001)
        #expect(m.nickname(for: jan) == "Jano")
        m.set("   ", for: jan, at: 10)
        #expect(m.nickname(for: jan) == nil)
        #expect(m.entries[jan] != nil) // tombstone kept for the merge
    }

    @Test func hasNews() {
        let remote = map([(jan, "Janko", 10)])
        #expect(!remote.hasNews(comparedTo: remote))
        #expect(map([(jan, "Janko", 10), (eva, "E", 1)]).hasNews(comparedTo: remote))
        #expect(!map([(jan, "Old", 5)]).hasNews(comparedTo: remote))
    }

    @Test func validation() {
        #expect(PsstNicknameValidation.normalized("  Jan \n  Novák ") == "Jan Novák")
        #expect(PsstNicknameValidation.normalized("\u{0007}") == nil)
        #expect(PsstNicknameValidation.normalized(String(repeating: "a", count: 100))?.count == PsstNicknameValidation.maxLength)
        #expect(PsstNicknameValidation.isTooLong(String(repeating: "a", count: 65)))
    }
}

@Suite struct ResolutionTests {
    let names = map([(jan, "Janko", 1), (eva, nil, 2)])

    @Test func personNamePrecedence() {
        #expect(PsstNameResolver.personName(userID: jan, displayName: "Ján Novák", nicknames: names) == "Janko")
        #expect(PsstNameResolver.personName(userID: eva, displayName: "Eva", nicknames: names) == "Eva") // restored
        #expect(PsstNameResolver.personName(userID: "@x:psst.pro", displayName: "", nicknames: names) == "@x:psst.pro")
    }

    @Test func dmNamePrecedence() {
        // 1:1 DM without a room name: my custom name.
        #expect(PsstNameResolver.roomName(isDM: true, rawName: nil, heroIDs: [jan], computedName: "Ján Novák", nicknames: names) == "Janko")
        #expect(PsstNameResolver.roomName(isDM: true, rawName: "", heroIDs: [jan], computedName: "Ján Novák", nicknames: names) == "Janko")
        // The DM was given a name: everybody's choice wins.
        #expect(PsstNameResolver.roomName(isDM: true, rawName: "Projekt", heroIDs: [jan], computedName: "Projekt", nicknames: names) == "Projekt")
        // Groups and DMs with more people keep the SDK name.
        #expect(PsstNameResolver.roomName(isDM: false, rawName: nil, heroIDs: [jan], computedName: "Ján Novák", nicknames: names) == "Ján Novák")
        #expect(PsstNameResolver.roomName(isDM: true, rawName: nil, heroIDs: [jan, eva], computedName: "Ján a Eva", nicknames: names) == "Ján a Eva")
        // No custom name for the partner.
        #expect(PsstNameResolver.roomName(isDM: true, rawName: nil, heroIDs: [eva], computedName: "Eva", nicknames: names) == "Eva")
    }

    @Test func storeHooks() {
        let store = PsstNicknameStore(directory: nil)
        store.replace(with: PsstNicknameLocalCopy(map: names, roomID: "!private:psst.pro"))
        #expect(store.displayName(for: jan, original: "Ján Novák") == "Janko")
        #expect(store.originalName(for: jan) == "Ján Novák") // remembered for the profile screen
        #expect(store.displayName(for: eva, original: "Eva") == "Eva")
        #expect(store.displayName(for: "@x:psst.pro", original: nil) == nil)

        #expect(store.roomName(roomID: "!dm:psst.pro", isDM: true, rawName: nil, heroIDs: [jan], computedName: "Ján Novák") == "Janko")
        _ = store.roomName(roomID: "!group:psst.pro", isDM: false, rawName: "G", heroIDs: [jan], computedName: "G")
        #expect(store.directRoomIDs(matchingSearch: "jank") == ["!dm:psst.pro"])
        #expect(store.directRoomIDs(matchingSearch: "JÁNK") == ["!dm:psst.pro"]) // case + diacritics
        #expect(store.directRoomIDs(matchingSearch: "Novák").isEmpty) // the original name is matched by the SDK itself
        #expect(store.directRoomIDs(matchingSearch: " ").isEmpty)
        #expect(store.isPrivateStoreRoom("!private:psst.pro"))
        #expect(!store.isPrivateStoreRoom("!dm:psst.pro"))
    }

    @Test func storePersistsPerAccount() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("psst-contacts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PsstNicknameStore(directory: dir)
        store.configure(accountID: "@me:psst.pro")
        store.setLocal("Janko", for: jan, now: 5)
        #expect(store.localCopy.needsPublish)

        let again = PsstNicknameStore(directory: dir)
        again.configure(accountID: "@me:psst.pro")
        #expect(again.nickname(for: jan) == "Janko")
        again.configure(accountID: "@other:psst.pro")
        #expect(again.nickname(for: jan) == nil)
    }
}
