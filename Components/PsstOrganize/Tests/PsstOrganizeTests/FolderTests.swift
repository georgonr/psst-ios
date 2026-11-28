// PSST (L2-B): folder rules, codec and view models.
import Foundation
@testable import PsstOrganize
import Testing

@Suite struct FolderRuleTests {
    let dm = PsstChatInfo(id: "!dm:x", name: "Anna", kind: .direct)
    let dmUnread = PsstChatInfo(id: "!dm2:x", name: "Boss", kind: .direct, isUnread: true)
    let group = PsstChatInfo(id: "!g:x", name: "Team", kind: .group, isUnread: true)
    let mutedGroup = PsstChatInfo(id: "!g2:x", name: "Family", kind: .group, isMuted: true)
    let channel = PsstChatInfo(id: "!c:x", name: "News", kind: .channel)
    let saved = PsstChatInfo(id: "!s:x", name: "Saved", kind: .saved)
    let invite = PsstChatInfo(id: "!i:x", name: "Invite", kind: .group, isJoined: false)

    var all: [PsstChatInfo] { [dm, dmUnread, group, mutedGroup, channel, saved, invite] }

    @Test func typeRules() {
        #expect(PsstFolder(name: "DMs", includeDirect: true).roomIDs(in: all) == ["!dm:x", "!dm2:x"])
        #expect(PsstFolder(name: "G", includeGroups: true).roomIDs(in: all) == ["!g:x", "!g2:x"])
        #expect(PsstFolder(name: "C", includeChannels: true).roomIDs(in: all) == ["!c:x"])
    }

    @Test func savedRoomAndInvitesOnlyExplicitly() {
        let everything = PsstFolder(name: "E", includeDirect: true, includeGroups: true, includeChannels: true)
        #expect(!everything.contains(saved))
        #expect(!everything.contains(invite))
        #expect(PsstFolder(name: "S", includedRoomIDs: ["!s:x"]).contains(saved))
        #expect(!PsstFolder(name: "I", includedRoomIDs: ["!i:x"]).contains(invite))
    }

    @Test func explicitIncludeAndExcludeWin() {
        let work = PsstFolder(name: "Work", includedRoomIDs: ["!dm2:x"], includeGroups: true, excludedRoomIDs: ["!g2:x"])
        #expect(work.roomIDs(in: all) == ["!dm2:x", "!g:x"])
        // exclusion beats inclusion
        let both = PsstFolder(name: "B", includedRoomIDs: ["!dm:x"], excludedRoomIDs: ["!dm:x"])
        #expect(both.roomIDs(in: all).isEmpty)
    }

    @Test func excludeReadAndMutedApplyToAllCandidates() {
        let unread = PsstFolder(name: "U", includedRoomIDs: ["!dm:x"], includeGroups: true, excludeRead: true)
        #expect(unread.roomIDs(in: all) == ["!g:x"])
        let notMuted = PsstFolder(name: "M", includeGroups: true, excludeMuted: true)
        #expect(notMuted.roomIDs(in: all) == ["!g:x"])
    }

    @Test func validity() {
        #expect(!PsstFolder(name: "  ", includeDirect: true).isValid)
        #expect(!PsstFolder(name: "Empty").isValid)
        #expect(PsstFolder(name: "One", includedRoomIDs: ["!a:x"]).isValid)
        #expect(PsstFolder(name: "Work", emoji: "💼").title == "💼 Work")
    }
}

@Suite struct FolderCodecTests {
    @Test func roundTrip() throws {
        let set = PsstFolderSet(folders: [
            PsstFolder(id: "a", name: "Work", emoji: "💼", includedRoomIDs: ["!1:x"], includeGroups: true,
                       excludedRoomIDs: ["!2:x"], excludeMuted: true),
            PsstFolder(id: "b", name: "Unread", includeDirect: true, includeChannels: true, excludeRead: true)
        ])
        let json = set.encoded()
        #expect(try PsstFolderSet.decode(json) == set)
        // order is kept
        #expect(try PsstFolderSet.decode(json).folders.map(\.id) == ["a", "b"])
        // canonical: encoding is stable
        #expect(try PsstFolderSet.decode(json).encoded() == json)
    }

    @Test func wireFormat() throws {
        let json = PsstFolderSet(folders: [PsstFolder(id: "a", name: "W", includedRoomIDs: ["!1:x"], includeGroups: true)]).encoded()
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        let folder = try #require((object["folders"] as? [[String: Any]])?.first)
        let include = try #require(folder["include"] as? [String: Any])
        #expect(include["room_ids"] as? [String] == ["!1:x"])
        #expect(include["groups"] as? Bool == true)
        #expect(folder["emoji"] == nil)
        // Nothing but names, rules and room IDs.
        #expect(Set(folder.keys) == ["id", "name", "include", "exclude"])
    }

    @Test func tolerantDecoding() throws {
        let json = #"""
        {"version":1,"extra":true,"folders":[
          {"id":"a","name":"A","include":{"room_ids":["!1:x","!1:x","not-a-room",5],"direct":1},"future":"x"},
          {"id":"a","name":"Duplicate"},
          {"name":"No id"},
          "garbage",
          {"id":"b","name":"B","emoji":""}
        ]}
        """#
        let set = try PsstFolderSet.decode(json)
        #expect(set.folders.map(\.id) == ["a", "b"])
        #expect(set.folders[0].includedRoomIDs == ["!1:x"])
        #expect(set.folders[0].includeDirect)
        #expect(set.folders[1].emoji == nil)
        #expect(!set.isReadOnly)
    }

    @Test func newerVersionIsReadOnly() throws {
        let set = try PsstFolderSet.decode(#"{"version":2,"folders":[{"id":"a","name":"A"}]}"#)
        #expect(set.isReadOnly)
        #expect(set.folders.count == 1)
    }

    @Test func invalidDocuments() {
        #expect(throws: PsstFolderSet.DecodingError.notJSON) { try PsstFolderSet.decode("nope") }
        #expect(throws: PsstFolderSet.DecodingError.missingFolders) { try PsstFolderSet.decode(#"{"version":1}"#) }
    }

    @Test func editing() {
        var set = PsstFolderSet(folders: ["a", "b", "c"].map { PsstFolder(id: $0, name: $0, includeDirect: true) })
        set.move(fromOffsets: [0], toOffset: 3)
        #expect(set.folders.map(\.id) == ["b", "c", "a"])
        set.move(fromOffsets: [2], toOffset: 0)
        #expect(set.folders.map(\.id) == ["a", "b", "c"])
        set.upsert(PsstFolder(id: "b", name: "B2", includeDirect: true))
        #expect(set.folders[1].name == "B2")
        set.delete(id: "a")
        #expect(set.folders.map(\.id) == ["b", "c"])
        set.folders[0].includedRoomIDs = ["!gone:x", "!here:x"]
        set.prune(leftRoomIDs: ["!gone:x"])
        #expect(set.folders[0].includedRoomIDs == ["!here:x"])

        var full = PsstFolderSet(folders: (0..<PsstFolderSet.maximumFolderCount).map { PsstFolder(id: "\($0)", name: "\($0)", includeDirect: true) })
        full.upsert(PsstFolder(id: "extra", name: "x", includeDirect: true))
        #expect(full.folders.count == PsstFolderSet.maximumFolderCount)
    }
}

@MainActor @Suite struct FoldersModelTests {
    func makeModel() -> (PsstFoldersModel, PsstChannelCache) {
        let defaults = UserDefaults(suiteName: "psst.organize.tests.\(UUID().uuidString)")!
        let cache = PsstChannelCache(defaults: defaults)
        return (PsstFoldersModel(channelCache: cache), cache)
    }

    let chats = [
        PsstChatInfo(id: "!dm:x", name: "Anna", kind: .direct, isUnread: true),
        PsstChatInfo(id: "!g:x", name: "Team", kind: .group),
        PsstChatInfo(id: "!c:x", name: "News", kind: .group, isUnread: true),
        PsstChatInfo(id: "!s:x", name: "Saved", kind: .group)
    ]

    @Test func selectionDrivesTheFilter() {
        let (model, _) = makeModel()
        model.updateChats(chats)
        model.applyRemote(json: PsstFolderSet(folders: [PsstFolder(id: "d", name: "DM", includeDirect: true)]).encoded())
        #expect(model.filterRoomIDs == nil)
        model.selectedFolderID = "d"
        #expect(model.filterRoomIDs == ["!dm:x"])
        #expect(model.unreadCount(in: model.folders[0]) == 1)
        // the folder disappears on another device → back to "All"
        model.applyRemote(json: #"{"version":1,"folders":[]}"#)
        #expect(model.selectedFolderID == nil)
        #expect(model.filterRoomIDs == nil)
    }

    @Test func savedRoomIsClassified() {
        let (model, _) = makeModel()
        model.savedRoomID = "!s:x"
        model.updateChats(chats)
        #expect(model.chats.first { $0.id == "!s:x" }?.kind == .saved)
    }

    @Test func channelsAreDetectedAndCached() async throws {
        let (model, cache) = makeModel()
        model.channelLookup = { $0 == "!c:x" }
        model.applyRemote(json: PsstFolderSet(folders: [PsstFolder(id: "c", name: "C", includeChannels: true)]).encoded())
        model.updateChats(chats)
        model.selectedFolderID = "c"
        for _ in 0..<100 where model.filterRoomIDs != ["!c:x"] {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.filterRoomIDs == ["!c:x"])
        #expect(cache.channelRoomIDs == ["!c:x"])
        #expect(cache.wasChecked("!g:x"))
    }

    @Test func noChannelLookupsWithoutAChannelRule() async throws {
        let (model, cache) = makeModel()
        model.channelLookup = { _ in Issue.record("unexpected lookup"); return nil }
        model.updateChats(chats)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!cache.wasChecked("!g:x"))
    }

    @Test func savePersistsAndRollsBackOnFailure() async throws {
        let (model, _) = makeModel()
        var written: [String] = []
        model.persist = { written.append($0); return written.count == 1 }
        model.save(PsstFolder(id: "a", name: "A", includeDirect: true))
        #expect(model.folders.count == 1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(written.count == 1)
        #expect(try PsstFolderSet.decode(written[0]).folders.map(\.id) == ["a"])

        model.delete(id: "a") // the second write fails
        #expect(model.folders.isEmpty)
        for _ in 0..<100 where model.errorMessage == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.folders.map(\.id) == ["a"])
        #expect(model.errorMessage != nil)
    }

    @Test func remoteEchoIgnoredWhileWriting() async throws {
        let (model, _) = makeModel()
        model.persist = { _ in try? await Task.sleep(for: .milliseconds(100)); return true }
        model.save(PsstFolder(id: "a", name: "A", includeDirect: true))
        model.applyRemote(json: #"{"version":1,"folders":[]}"#) // stale echo
        #expect(model.folders.map(\.id) == ["a"])
    }

    @Test func readOnlyRefusesEdits() {
        let (model, _) = makeModel()
        model.applyRemote(json: #"{"version":9,"folders":[{"id":"a","name":"A","include":{"direct":true}}]}"#)
        model.delete(id: "a")
        #expect(model.folders.count == 1)
        #expect(model.errorMessage != nil)
    }

    @Test func suggestionsSkipExistingNames() {
        let (model, _) = makeModel()
        let count = model.suggestions.count
        model.addSuggestion(model.suggestions[0])
        #expect(model.suggestions.count == count - 1)
        #expect(model.folders[0].id != "suggested.unread")
    }
}

@MainActor @Suite struct FolderEditorTests {
    @Test func includeExcludeAreExclusive() {
        var saved: PsstFolder?
        let editor = PsstFolderEditorModel(folder: nil, chats: [PsstChatInfo(id: "!a:x", name: "A", kind: .group)]) { saved = $0 }
        #expect(editor.isNew)
        #expect(!editor.canSave)
        #expect(editor.validationMessage != nil)
        editor.toggleIncluded("!a:x")
        editor.toggleExcluded("!a:x")
        #expect(editor.draft.includedRoomIDs.isEmpty)
        #expect(editor.draft.excludedRoomIDs == ["!a:x"])
        editor.toggleIncluded("!a:x")
        #expect(editor.draft.excludedRoomIDs.isEmpty)
        editor.draft.name = "  Work  "
        editor.draft.emoji = " 💼💼 "
        #expect(editor.canSave)
        #expect(editor.matchingChats.map(\.id) == ["!a:x"])
        #expect(editor.save())
        #expect(saved?.name == "Work")
        #expect(saved?.emoji == "💼")
    }

    @Test func chatsAreSortedByName() {
        let editor = PsstFolderEditorModel(folder: nil, chats: [PsstChatInfo(id: "!b:x", name: "beta", kind: .group),
                                                                PsstChatInfo(id: "!a:x", name: "Alpha", kind: .group)]) { _ in }
        #expect(editor.chats.map(\.name) == ["Alpha", "beta"])
        #expect(editor.name(of: "!a:x") == "Alpha")
        #expect(editor.name(of: "!zzz:x") == "!zzz:x")
    }
}
