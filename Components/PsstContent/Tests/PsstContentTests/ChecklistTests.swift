// PSST (L2c): checklist codec, fallback body and reaction aggregation.
import Foundation
@testable import PsstContent
import Testing

@Suite struct ChecklistCodecTests {
    @Test func makeNormalizesAndDeduplicates() throws {
        let checklist = try #require(PsstChecklist.make(title: "  Nákup \n", itemTexts: ["  mlieko ", "", "Mlieko", "chlieb\nčerstvý", String(repeating: "x", count: 300)],
                                                        allowOthersToAdd: true))
        #expect(checklist.title == "Nákup")
        #expect(checklist.items.map(\.text) == ["mlieko", "chlieb čerstvý", String(repeating: "x", count: PsstChecklist.maxItemLength)])
        #expect(Set(checklist.items.map(\.id)).count == 3)
        #expect(PsstChecklist.make(title: "x", itemTexts: ["  ", ""], allowOthersToAdd: false) == nil)
    }

    @Test func roundTripThroughEventJSON() throws {
        let checklist = PsstChecklist(id: "abc", title: "Výlet <víkend>", items: [.init(id: "1", text: "Stan & spacie vaky")], allowOthersToAdd: false)
        let content = checklist.contentJSONObject
        let event: [String: Any] = ["type": "m.room.message", "sender": "@a:psst.pro", "content": content]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: event, options: [.prettyPrinted]), as: UTF8.self)
        #expect(PsstChecklist.decode(eventJSON: json) == checklist)
        // content only works too
        let contentJSON = String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
        #expect(PsstChecklist.decode(eventJSON: contentJSON) == checklist)
    }

    @Test func wireFormatUsesSnakeCaseAndNamespacedKey() throws {
        let checklist = PsstChecklist(id: "abc", title: "T", items: [.init(id: "1", text: "a")], allowOthersToAdd: true)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(checklist.extraContentJSON.utf8)) as? [String: Any])
        let inner = try #require(object["eu.macet.psst.checklist"] as? [String: Any])
        #expect(inner["allow_others_to_add"] as? Bool == true)
        #expect(inner["id"] as? String == "abc")
        #expect((inner["items"] as? [[String: Any]])?.first?["text"] as? String == "a")
        #expect(object.count == 1)
    }

    @Test func readableFallbackBody() {
        let checklist = PsstChecklist(id: "x", title: "Nákup", items: [.init(id: "1", text: "mlieko"), .init(id: "2", text: "<b>chlieb</b>")], allowOthersToAdd: true)
        #expect(checklist.body == "📋 Nákup\n☐ mlieko\n☐ <b>chlieb</b>")
        #expect(checklist.formattedBody == "<p><strong>📋 Nákup</strong></p><ul><li>☐ mlieko</li><li>☐ &lt;b&gt;chlieb&lt;/b&gt;</li></ul>")
        #expect(checklist.contentJSONObject["msgtype"] as? String == "m.text")
        #expect(PsstChecklist.bodyMayBeChecklist(checklist.body))
        let untitled = PsstChecklist(id: "x", title: "", items: [.init(id: "1", text: "a")], allowOthersToAdd: true)
        #expect(untitled.body == "☐ a")
    }

    @Test func rejectsForeignOrBrokenContent() {
        #expect(PsstChecklist.decode(eventJSON: nil) == nil)
        #expect(PsstChecklist.decode(eventJSON: "not json") == nil)
        #expect(PsstChecklist.decode(eventJSON: #"{"content":{"msgtype":"m.text","body":"☐ a"}}"#) == nil)
        #expect(PsstChecklist.decode(eventJSON: #"{"content":{"eu.macet.psst.checklist":{"id":"x","items":[]}}}"#) == nil)
        #expect(PsstChecklist.decode(eventJSON: #"{"content":{"eu.macet.psst.checklist":"x"}}"#) == nil)
        // missing optional fields default, duplicates are dropped
        let decoded = PsstChecklist.decode(eventJSON: #"{"content":{"eu.macet.psst.checklist":{"id":"x","items":[{"id":"1","text":"a"},{"id":"2","text":"A"}]}}}"#)
        #expect(decoded?.items.count == 1)
        #expect(decoded?.allowOthersToAdd == false)
        #expect(decoded?.title == "")
    }
}

@Suite struct ChecklistAggregationTests {
    let author = "@author:psst.pro"
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func checklist(allowOthers: Bool) -> PsstChecklist {
        PsstChecklist(id: "c", title: "T", items: [.init(id: "1", text: "Mlieko"), .init(id: "2", text: "Chlieb")], allowOthersToAdd: allowOthers)
    }

    @Test func ticksShowWhoAndWhen() {
        let reactions = [
            PsstReaction(key: "✅ Mlieko", senders: [.init(userID: "@b:psst.pro", date: t0.addingTimeInterval(20)),
                                                    .init(userID: "@a:psst.pro", date: t0.addingTimeInterval(10))]),
            PsstReaction(key: "👍", senders: [.init(userID: "@a:psst.pro", date: t0)])
        ]
        let state = PsstChecklistAggregator.aggregate(checklist: checklist(allowOthers: false), authorID: author, reactions: reactions)
        #expect(state.items[0].isDone)
        #expect(state.items[0].ticks.map(\.userID) == ["@a:psst.pro", "@b:psst.pro"]) // oldest first
        #expect(state.items[0].isTicked(by: "@b:psst.pro"))
        #expect(!state.items[1].isDone)
        #expect(state.doneCount == 1)
        #expect(state.consumedReactionKeys == ["✅ Mlieko"]) // 👍 stays in the normal reaction strip
    }

    @Test func tickMatchingIsCaseInsensitiveAndIgnoresUnknownItems() {
        let reactions = [PsstReaction(key: "✅ mlieko", senders: [.init(userID: "@a:psst.pro", date: t0)]),
                         PsstReaction(key: "✅ Maslo", senders: [.init(userID: "@a:psst.pro", date: t0)])]
        let state = PsstChecklistAggregator.aggregate(checklist: checklist(allowOthers: false), authorID: author, reactions: reactions)
        #expect(state.items[0].isDone)
        #expect(!state.consumedReactionKeys.contains("✅ Maslo"))
    }

    @Test func additionsRespectTheSetting() {
        let reactions = [
            PsstReaction(key: "➕ Maslo", senders: [.init(userID: "@other:psst.pro", date: t0.addingTimeInterval(5))]),
            PsstReaction(key: "➕ Syr", senders: [.init(userID: author, date: t0.addingTimeInterval(1))]),
            PsstReaction(key: "✅ Maslo", senders: [.init(userID: author, date: t0.addingTimeInterval(9))])
        ]
        let closed = PsstChecklistAggregator.aggregate(checklist: checklist(allowOthers: false), authorID: author, reactions: reactions)
        #expect(closed.items.map(\.text) == ["Mlieko", "Chlieb", "Syr"])
        #expect(closed.items[2].addedBy == author)
        #expect(!closed.consumedReactionKeys.contains("➕ Maslo")) // not hidden: still visible as a plain reaction
        #expect(!closed.consumedReactionKeys.contains("✅ Maslo"))
        #expect(!closed.canAdd(userID: "@other:psst.pro"))
        #expect(closed.canAdd(userID: author))

        let open = PsstChecklistAggregator.aggregate(checklist: checklist(allowOthers: true), authorID: author, reactions: reactions)
        #expect(open.items.map(\.text) == ["Mlieko", "Chlieb", "Syr", "Maslo"]) // ordered by time of addition
        #expect(open.items[3].addedBy == "@other:psst.pro")
        #expect(open.items[3].isDone)
        #expect(open.consumedReactionKeys == ["➕ Maslo", "➕ Syr", "✅ Maslo"])
    }

    @Test func duplicateAdditionsAreMerged() {
        let reactions = [PsstReaction(key: "➕ mlieko", senders: [.init(userID: author, date: t0)]),
                         PsstReaction(key: "➕ Vajcia", senders: [.init(userID: "@x:psst.pro", date: t0.addingTimeInterval(3)),
                                                                  .init(userID: "@y:psst.pro", date: t0.addingTimeInterval(2))])]
        let state = PsstChecklistAggregator.aggregate(checklist: checklist(allowOthers: true), authorID: author, reactions: reactions)
        #expect(state.items.map(\.text) == ["Mlieko", "Chlieb", "Vajcia"])
        #expect(state.items[2].addedBy == "@y:psst.pro") // earliest adder
        #expect(state.consumedReactionKeys.contains("➕ mlieko"))
    }

    @Test func addReactionKeyValidation() {
        let state = PsstChecklistAggregator.aggregate(checklist: checklist(allowOthers: false), authorID: author, reactions: [])
        #expect(state.addReactionKey(text: "  Maslo ", userID: author) == "➕ Maslo")
        #expect(state.addReactionKey(text: "mlieko", userID: author) == nil)
        #expect(state.addReactionKey(text: "  ", userID: author) == nil)
        #expect(state.addReactionKey(text: "Maslo", userID: "@other:psst.pro") == nil)
        #expect(state.items[0].tickKey == "✅ Mlieko")
    }
}

@Suite @MainActor struct ChecklistComposerTests {
    @Test func composerBuildsChecklist() {
        let model = PsstChecklistComposerModel()
        #expect(!model.canCreate)
        model.title = "Nákup"
        model.items[0].text = "mlieko"
        #expect(model.canCreate)
        model.addItem()
        #expect(model.items.count == 3)
        model.remove(model.items[1])
        #expect(model.items.count == 2)
        model.allowOthersToAdd = false
        #expect(model.checklist?.items.map(\.text) == ["mlieko"])
        #expect(model.checklist?.allowOthersToAdd == false)
    }
}
