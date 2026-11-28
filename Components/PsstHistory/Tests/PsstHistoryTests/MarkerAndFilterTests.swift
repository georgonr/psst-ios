import Foundation
@testable import PsstHistory
import Testing

@Suite struct MarkerCodecTests {
    @Test func roundTrip() throws {
        let marker = HistoryClearedMarker(clearedBeforeTimestamp: 1_800_000_000_123, clearedBeforeEventID: "$abc:psst.pro")
        #expect(marker.json == #"{"cleared_before_event":"$abc:psst.pro","cleared_before_ts":1800000000123,"version":1}"#)
        #expect(HistoryClearedMarker.parse(marker.json) == marker)
    }

    @Test func lenientDecoding() {
        #expect(HistoryClearedMarker.parse(#"{"cleared_before_ts": 5}"#) == HistoryClearedMarker(clearedBeforeTimestamp: 5, clearedBeforeEventID: nil))
        #expect(HistoryClearedMarker.parse(#"{"version":1,"cleared_before_ts":"7"}"#)?.clearedBeforeTimestamp == 7)
        #expect(HistoryClearedMarker.parse(#"{"version":2,"cleared_before_ts":9.0,"future":true}"#)?.clearedBeforeTimestamp == 9)
        // Not an event ID: ignored, the timestamp still counts.
        #expect(HistoryClearedMarker.parse(#"{"cleared_before_ts":9,"cleared_before_event":"x"}"#)?.clearedBeforeEventID == nil)
        // Unset / deleted (empty content) or garbage = no cutoff.
        #expect(HistoryClearedMarker.parse("{}") == nil)
        #expect(HistoryClearedMarker.parse("not json") == nil)
        #expect(HistoryClearedMarker.parse(nil) == nil)
    }

    @Test func noContentInTheMarker() throws {
        let marker = HistoryClearedMarker(clearedBeforeTimestamp: 1, clearedBeforeEventID: "$e")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(marker.json.utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["version", "cleared_before_ts", "cleared_before_event"])
    }

    @Test func cutoffOnlyMovesForward() {
        let old = HistoryClearedMarker(clearedBeforeTimestamp: 100, clearedBeforeEventID: "$a")
        let new = HistoryClearedMarker(clearedBeforeTimestamp: 200, clearedBeforeEventID: "$b")
        #expect(old.merged(with: new) == new)
        #expect(new.merged(with: old) == new)
        #expect(new.merged(with: nil) == new)
    }

    @Test func indexRoundTripAndLimit() {
        var index = HistoryClearedIndex()
        let first = index.record(roomID: "!a:psst.pro", marker: .init(clearedBeforeTimestamp: 10, clearedBeforeEventID: "$x"))
        let older = index.record(roomID: "!a:psst.pro", marker: .init(clearedBeforeTimestamp: 5, clearedBeforeEventID: nil))
        let second = index.record(roomID: "!b:psst.pro", marker: .init(clearedBeforeTimestamp: 20, clearedBeforeEventID: nil))
        #expect(first && !older && second)
        #expect(HistoryClearedIndex.parse(index.json) == index)
        #expect(HistoryClearedIndex.parse(#"{"rooms":{"notaroom":{"cleared_before_ts":1},"!c:x":{"cleared_before_ts":2}}}"#).rooms.keys.sorted() == ["!c:x"])

        var big = HistoryClearedIndex()
        for i in 0..<(HistoryClearedIndex.maximumRooms + 50) {
            big.record(roomID: "!r\(i):psst.pro", marker: .init(clearedBeforeTimestamp: UInt64(i), clearedBeforeEventID: "$e\(i):psst.pro"))
        }
        let parsed = HistoryClearedIndex.parse(big.json)
        #expect(parsed.rooms.count == HistoryClearedIndex.maximumRooms)
        #expect(parsed.rooms["!r0:psst.pro"] == nil) // the oldest are dropped
        #expect(big.json.utf8.count < 64 * 1024)
    }
}

@Suite struct CutoffStoreTests {
    @Test func appliesOnlyNewerAndPersists() throws {
        let suite = "psst-history-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HistoryCutoffStore(defaults: defaults)
        let advanced = Locked<[String]>([])
        store.setAdvanceHandler { roomID, _ in advanced.mutate { $0.append(roomID) } }
        #expect(store.apply(roomID: "!r", marker: .init(clearedBeforeTimestamp: 100, clearedBeforeEventID: nil)))
        #expect(!store.apply(roomID: "!r", marker: .init(clearedBeforeTimestamp: 50, clearedBeforeEventID: nil)))
        #expect(!store.apply(roomID: "!r", marker: .init(clearedBeforeTimestamp: 100, clearedBeforeEventID: nil)))
        #expect(store.apply(roomID: "!r", marker: .init(clearedBeforeTimestamp: 150, clearedBeforeEventID: "$x")))
        #expect(advanced.value == ["!r", "!r"])
        // After a restart (new store on the same defaults) the cutoff is still there.
        let reloaded = HistoryCutoffStore(defaults: defaults)
        #expect(reloaded.marker(for: "!r")?.clearedBeforeTimestamp == 150)
        reloaded.reset()
        #expect(HistoryCutoffStore(defaults: defaults).marker(for: "!r") == nil)
    }
}

@Suite struct CutoffFilterTests {
    let marker = HistoryClearedMarker(clearedBeforeTimestamp: 1_000_000, clearedBeforeEventID: "$cut")

    func at(_ ms: UInt64, _ id: String? = nil) -> HistoryTimelineEntry {
        .event(timestamp: Date(timeIntervalSince1970: Double(ms) / 1000), eventID: id)
    }

    @Test func hidesEverythingUpToTheCutoff() {
        let entries: [HistoryTimelineEntry] = [.other, .dayDivider, at(500_000, "$a"), at(1_000_000, "$cut"),
                                               .readMarker, .dayDivider, at(1_000_001, "$new"), at(2_000_000, nil)]
        let visible = HistoryCutoffFilter.visibleIndices(entries, marker: marker)
        // The start item stays, the first day divider loses all its events, the read marker before a visible event
        // stays, the second divider stays, both new events (incl. a local echo without event ID) stay.
        #expect(visible == [0, 4, 5, 6, 7])
        #expect(HistoryCutoffFilter.reachesCutoff(entries, marker: marker))
    }

    @Test func eventIDMatchHidesEvenWithSkewedTimestamp() {
        #expect(HistoryCutoffFilter.visibleIndices([at(5_000_000, "$cut"), at(5_000_001, "$x")], marker: marker) == [1])
    }

    @Test func dateMillisecondRoundTripDoesNotHideTheNextMillisecond() {
        // origin_server_ts → Date → ms must not round the next event down onto the cutoff.
        let cutoff: UInt64 = 1_799_999_999_999
        let marker = HistoryClearedMarker(clearedBeforeTimestamp: cutoff, clearedBeforeEventID: nil)
        let next = Date(timeIntervalSince1970: TimeInterval(cutoff + 1) / 1000)
        #expect(!marker.hides(date: next, eventID: nil))
        #expect(marker.hides(date: Date(timeIntervalSince1970: TimeInterval(cutoff) / 1000), eventID: nil))
    }

    @Test func readMarkerBeforeHiddenEventIsDropped() {
        let entries: [HistoryTimelineEntry] = [.readMarker, at(10, "$a"), at(2_000_000, "$b")]
        #expect(HistoryCutoffFilter.visibleIndices(entries, marker: marker) == [2])
    }

    @Test func noMarkerKeepsEverything() {
        let entries: [HistoryTimelineEntry] = [.dayDivider, at(1), .readMarker]
        #expect(HistoryCutoffFilter.visibleIndices(entries, marker: nil) == [0, 1, 2])
        #expect(!HistoryCutoffFilter.reachesCutoff(entries, marker: nil))
        #expect(!HistoryCutoffFilter.reachesCutoff([at(2_000_000)], marker: marker))
    }

    @Test func roomListPreview() {
        #expect(HistoryCutoffFilter.hidesPreview(lastMessageDate: Date(timeIntervalSince1970: 999), marker: marker))
        #expect(!HistoryCutoffFilter.hidesPreview(lastMessageDate: Date(timeIntervalSince1970: 1001), marker: marker))
        #expect(!HistoryCutoffFilter.hidesPreview(lastMessageDate: nil, marker: marker))
        #expect(!HistoryCutoffFilter.hidesPreview(lastMessageDate: Date(timeIntervalSince1970: 1), marker: nil))
    }
}

final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value
    init(_ value: Value) { storage = value }
    var value: Value { lock.withLock { storage } }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&storage) } }
}
