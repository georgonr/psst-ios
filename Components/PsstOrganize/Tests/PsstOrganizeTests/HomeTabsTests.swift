// PSST (R-2701-IOS C): the iPhone bottom bar, the „+“ menu and the „Kanály“ tab.
import Foundation
@testable import PsstOrganize
import Testing

@Suite struct HomeTabsTests {
    @Test func barHasFourTabsInOrder() {
        #expect(PsstHomeTab.bar() == [.chats, .channels, .walkie, .lora])
        #expect(PsstHomeTab.bar(showsLoRa: false) == [.chats, .channels, .walkie])
    }

    @Test func everyTabHasALabelAndTheBarItemsHaveIcons() {
        for tab in PsstHomeTab.allCases {
            #expect(!tab.title.isEmpty && !tab.title.hasPrefix("home_tab_"), "\(tab)")
        }
        #expect(PsstHomeTab.chats.systemImage == nil) // the app's Compound chat icon
        #expect(PsstHomeTab.walkie.systemImage == "antenna.radiowaves.left.and.right")
        #expect(PsstHomeTab.channels.systemImage != nil && PsstHomeTab.lora.systemImage != nil)
        #expect(Set(PsstHomeTab.allCases.compactMap(\.systemImage)).count == 3)
    }

    @Test func slovakAndEnglishLabels() throws {
        func table(_ lang: String) throws -> [String: String] {
            let url = L10nTests.root.appendingPathComponent("Sources/PsstOrganize/Resources/\(lang).lproj/Localizable.strings")
            return try #require(NSDictionary(contentsOf: url) as? [String: String])
        }
        let sk = try table("sk"), en = try table("en")
        #expect(["chats", "channels", "walkie", "lora"].map { sk["home_tab_\($0)"] } == ["Rozhovory", "Kanály", "Vysielačka", "LoRa"])
        #expect(["chats", "channels", "walkie", "lora"].map { en["home_tab_\($0)"] } == ["Chats", "Channels", "Walkie-talkie", "LoRa"])
        #expect(sk["home_add_walkie"] == "Nová vysielačka")
    }

    @Test func searchTabOnlyWhereItLeavesTheBar() {
        #expect(PsstHomeTab.showsSearchTab(globalSearchEnabled: true, searchDetachesFromBar: true))
        #expect(!PsstHomeTab.showsSearchTab(globalSearchEnabled: true, searchDetachesFromBar: false))
        #expect(!PsstHomeTab.showsSearchTab(globalSearchEnabled: false, searchDetachesFromBar: true))
    }

    @Test func addMenuOffersChatGroupChannelCommunityAndWalkie() {
        #expect(PsstHomeAddAction.allCases == [.chat, .group, .channel, .community, .walkie])
        for action in PsstHomeAddAction.allCases {
            #expect(!action.title.isEmpty && !action.title.hasPrefix("home_add"), "\(action)")
        }
        #expect(!PsstHomeAddAction.menuLabel.isEmpty)
    }

    @Test func channelsTabListsChannelsOutsideCommunities() {
        let chats = [
            PsstChatInfo(id: "!dm:x", name: "Anna", kind: .direct, isUnread: true),
            PsstChatInfo(id: "!g:x", name: "Team", kind: .group),
            PsstChatInfo(id: "!b:x", name: "beta", kind: .channel),
            PsstChatInfo(id: "!a:x", name: "Alfa", kind: .channel),
            PsstChatInfo(id: "!z:x", name: "Zeta", kind: .channel, isUnread: true),
            PsstChatInfo(id: "!ann:x", name: "Oznámenia", kind: .channel, isUnread: true),
            PsstChatInfo(id: "!left:x", name: "Left", kind: .channel, isJoined: false),
            PsstChatInfo(id: "!s:x", name: "Saved", kind: .saved)
        ]
        let rows = PsstChannelsTabList.channels(in: chats, excluding: ["!ann:x"])
        #expect(rows.map(\.id) == ["!z:x", "!a:x", "!b:x"])
        #expect(PsstChannelsTabList.channels(in: [], excluding: []).isEmpty)
    }

    @MainActor @Test func channelsAreDetectedWithoutAChannelFolder() async throws {
        let defaults = UserDefaults(suiteName: "psst.organize.tests.\(UUID().uuidString)")!
        let model = PsstFoldersModel(channelCache: PsstChannelCache(defaults: defaults))
        model.channelLookup = { $0 == "!c:x" }
        model.detectsAllChannels = true
        model.updateChats([PsstChatInfo(id: "!g:x", name: "Team", kind: .group),
                           PsstChatInfo(id: "!c:x", name: "News", kind: .group)])
        for _ in 0..<100 where !model.chats.contains(where: { $0.kind == .channel }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(PsstChannelsTabList.channels(in: model.chats, excluding: []).map(\.id) == ["!c:x"])
        #expect(model.chats.first { $0.id == "!g:x" }?.kind == .group)
    }
}
