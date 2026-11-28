import Foundation
@testable import PsstTools
import Testing

func indexWithMockData() throws -> MessageSearchIndex {
    let index = try MessageSearchIndex(url: nil)
    index.upsert(MockData.messages())
    return index
}

@Suite struct NormalizationTests {
    @Test func foldingIsCaseAndDiacriticsInsensitive() {
        #expect(TextNormalizer.fold("Čakám na Ľuboša v Ďatelinke") == "cakam na lubosa v datelinke")
        #expect(TextNormalizer.fold("ÄÔŔĹ äôŕĺ ŇŤŽ") == "aorl aorl ntz")
        #expect(TextNormalizer.tokens("  Čo, ty?! 2027 ") == ["co", "ty", "2027"])
        #expect(TextNormalizer.matchExpression("Čakám \"x\" lub") == #""cakam"* "x"* "lub"*"#)
        #expect(TextNormalizer.matchExpression(" .,! ") == nil)
    }

    @Test func linkDetection() {
        #expect(TextNormalizer.containsLink("pozri https://psst.pro/x"))
        #expect(TextNormalizer.containsLink("www.psst.pro"))
        #expect(!TextNormalizer.containsLink("httpsnot a link"))
    }

    @Test func snippetHighlightsOriginalTextWithDiacritics() {
        let snippet = TextNormalizer.snippet("Ahoj, čakám ťa pred domom. Čakám dlho!", query: "cakam")
        #expect(snippet.text == "Ahoj, čakám ťa pred domom. Čakám dlho!")
        #expect(snippet.highlights == [6..<11, 27..<32])
        let characters = Array(snippet.text)
        #expect(String(characters[6..<11]) == "čakám" && String(characters[27..<32]) == "Čakám")
        // Only word starts match ("ak" does not light up inside "čakám")
        #expect(TextNormalizer.snippet("čakám", query: "kam").highlights.isEmpty)
    }

    @Test func longSnippetIsCutAroundTheMatch() {
        let body = String(repeating: "slovo ", count: 40) + "Ďatelinka " + String(repeating: "koniec ", count: 40)
        let snippet = TextNormalizer.snippet(body, query: "datel", radius: 30)
        #expect(snippet.text.hasPrefix("…") && snippet.text.hasSuffix("…"))
        let characters = Array(snippet.text)
        let highlight = try! #require(snippet.highlights.first)
        #expect(String(characters[highlight]) == "Ďatel")
    }
}

@Suite struct MessageSearchIndexTests {
    @Test func diacriticsInsensitivePrefixSearch() throws {
        let index = try indexWithMockData()
        #expect(Set(index.search("cakam", filter: SearchFilter()).map(\.message.eventID)) == ["$e1", "$e2"])
        #expect(index.search("ČAKÁM", filter: SearchFilter()).count == 2)
        #expect(index.search("datelin", filter: SearchFilter()).map(\.message.eventID) == ["$e2"])
        #expect(index.search("nezab klu", filter: SearchFilter()).map(\.message.eventID) == ["$e1"]) // all words, prefixes
        #expect(index.search("necakam", filter: SearchFilter()).map(\.message.eventID) == ["$e7"])
        #expect(index.search("xyz", filter: SearchFilter()).isEmpty)
        #expect(index.search("", filter: SearchFilter()).isEmpty)
        // newest first
        #expect(index.search("cakam", filter: SearchFilter()).map(\.message.eventID) == ["$e1", "$e2"])
    }

    @Test func filters() throws {
        let index = try indexWithMockData()
        #expect(index.search("cakam", filter: SearchFilter(roomID: "!lubo:psst.pro")).map(\.message.eventID) == ["$e2"])
        #expect(index.search("cakam", filter: SearchFilter(senderID: "@mama:psst.pro")).map(\.message.eventID) == ["$e1"])
        #expect(index.search("", filter: SearchFilter(category: .photos)).map(\.message.eventID) == ["$e4", "$e5", "$e9"])
        #expect(index.search("", filter: SearchFilter(roomID: "!rodina:psst.pro", category: .photos)).count == 3)
        #expect(index.search("", filter: SearchFilter(category: .files)).map(\.message.eventID) == ["$e6"])
        #expect(index.search("", filter: SearchFilter(category: .links)).map(\.message.eventID) == ["$e3", "$e8"])
        #expect(index.search("prezent", filter: SearchFilter(category: .links)).map(\.message.eventID) == ["$e3"])
        #expect(index.search("tatry", filter: SearchFilter(category: .photos)).map(\.message.eventID) == ["$e4"]) // file name
        #expect(index.search("", filter: SearchFilter(category: .all)).isEmpty)
        #expect(index.search("", filter: SearchFilter(category: .photos), limit: 1, offset: 1).map(\.message.eventID) == ["$e5"])
    }

    @Test func facets() throws {
        let index = try indexWithMockData()
        #expect(index.count() == 9)
        #expect(index.rooms().map(\.id) == ["!rodina:psst.pro", "!lubo:psst.pro", "!praca:psst.pro"])
        #expect(index.senders(roomID: "!lubo:psst.pro").map(\.name) == ["Ja", "Ľuboš Kováč"])
        #expect(index.senders(roomID: nil).count == 4)
    }

    @Test func editsReplaceAndRedactionsRemove() throws {
        let index = try indexWithMockData()
        var edited = try #require(MockData.messages().first { $0.eventID == "$e1" })
        edited.body = "Prídem neskôr, prepáč."
        index.upsert([edited])
        #expect(index.count() == 9)
        #expect(index.search("nezabudni", filter: SearchFilter()).isEmpty)
        #expect(index.search("pridem", filter: SearchFilter()).map(\.message.eventID) == ["$e1"])
        index.remove(eventIDs: ["$e1", "$unknown"])
        #expect(index.search("pridem", filter: SearchFilter()).isEmpty)
        #expect(!index.contains(eventID: "$e1"))
        index.removeRoom("!praca:psst.pro")
        #expect(index.count() == 5)
        index.wipe()
        #expect(index.count() == 0 && index.search("cakam", filter: SearchFilter()).isEmpty)
    }

    @Test func quotesAndOperatorsInQueriesAreSafe() throws {
        let index = try indexWithMockData()
        for query in ["\"", "AND", "OR NOT", "*", "a\"b", "(", "cakam)", "NEAR(x y)", "'; DROP TABLE messages; --"] {
            _ = index.search(query, filter: SearchFilter())
        }
        #expect(index.count() == 9)
    }

    @Test func persistsInAProtectedFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("psst-tools-search-\(UUID().uuidString)")
        try ProtectedStorage.prepare(directory)
        let url = directory.appendingPathComponent("search.sqlite")
        do {
            let index = try MessageSearchIndex(url: url)
            index.upsert(MockData.messages())
        }
        let reopened = try MessageSearchIndex(url: url)
        #expect(reopened.search("cakam", filter: SearchFilter()).count == 2)
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func feederDedupesAndRemoves() throws {
        let index = try MessageSearchIndex(url: nil)
        let feeder = SearchIndexFeeder(makeIndex: { _ in index })
        let messages = MockData.messages()
        feeder.feed(accountID: "@a", items: messages.map { .message($0) })
        feeder.feed(accountID: "@a", items: messages.map { .message($0) })
        feeder.flush()
        #expect(index.count() == 9)
        feeder.feed(accountID: "@a", items: [.removed(eventID: "$e2")])
        feeder.flush()
        #expect(index.count() == 8)
        #expect(feeder.index(accountID: "@a") === index)
        feeder.wipe(accountID: "@a")
        #expect(index.count() == 0)
    }

    @Test func accountFileNamesAreStableAndDistinct() {
        #expect(ProtectedStorage.accountFileStem("@a:psst.pro") == ProtectedStorage.accountFileStem("@a:psst.pro"))
        #expect(ProtectedStorage.accountFileStem("@a:psst.pro") != ProtectedStorage.accountFileStem("@b:psst.pro"))
        #expect(ProtectedStorage.accountFileStem("@a:psst.pro").count == 16)
    }
}

@MainActor
@Suite struct SearchModelTests {
    @Test func modelAppliesFilters() throws {
        let model = PsstSearchModel(index: try indexWithMockData(), query: "cakam")
        #expect(model.hits.count == 2)
        model.setRoom("!rodina:psst.pro")
        #expect(model.hits.map(\.message.eventID) == ["$e1"])
        #expect(model.roomName == "Rodina")
        model.setSender("@lubos:psst.pro")
        #expect(model.hits.isEmpty)
        model.setRoom("!praca:psst.pro") // Ľuboš never wrote there → sender filter dropped
        #expect(model.filter.senderID == nil)
        model.query = ""
        model.setCategory(.links)
        #expect(model.hits.map(\.message.eventID) == ["$e3", "$e8"])
    }

    @Test func fixedRoomCannotBeChanged() throws {
        let model = PsstSearchModel(index: try indexWithMockData(), query: "cakam", roomID: "!lubo:psst.pro")
        model.setRoom(nil)
        #expect(model.filter.roomID == "!lubo:psst.pro")
        #expect(model.hits.map(\.message.eventID) == ["$e2"])
    }
}

@Suite struct FeederRoomRemovalTests {
    @Test func removeRoomDropsItsMessages() throws {
        let index = try MessageSearchIndex(url: nil)
        let feeder = SearchIndexFeeder(makeIndex: { _ in index })
        feeder.feed(accountID: "@a", items: MockData.messages().map { .message($0) })
        feeder.removeRoom(accountID: "@a", roomID: "!rodina:psst.pro")
        feeder.flush()
        #expect(index.count() == 5)
        // After the removal the same items can be indexed again (the dedupe cache was reset).
        feeder.feed(accountID: "@a", items: MockData.messages().map { .message($0) })
        feeder.flush()
        #expect(index.count() == 9)
    }
}

/// PSST (L2-E): "Clear history" removes the chat's rows up to the cutoff, newer ones and other chats stay.
@Suite struct ClearHistoryIndexRemovalTests {
    @Test func removeRoomUpToCutoffKeepsNewerMessagesAndOtherRooms() throws {
        let index = try MessageSearchIndex(url: nil)
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func message(_ id: String, _ room: String, _ secondsAfterBase: Double) -> IndexedMessage {
            IndexedMessage(eventID: id, roomID: room, roomName: "R", senderID: "@a:psst.pro", senderName: "A",
                           timestamp: base.addingTimeInterval(secondsAfterBase), kind: .text, body: "sprava \(id)")
        }
        index.upsert([message("$old1", "!r:psst.pro", -60), message("$cut", "!r:psst.pro", 0),
                      message("$new", "!r:psst.pro", 1), message("$other", "!o:psst.pro", -60)])
        let feeder = SearchIndexFeeder(makeIndex: { _ in index })
        feeder.removeRoom(accountID: "@a", roomID: "!r:psst.pro", upTo: UInt64(base.timeIntervalSince1970 * 1000))
        feeder.flush()
        #expect(!index.contains(eventID: "$old1"))
        #expect(!index.contains(eventID: "$cut"))
        #expect(index.contains(eventID: "$new"))
        #expect(index.contains(eventID: "$other"))
        #expect(index.count() == 2)
    }
}
