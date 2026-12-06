//
// PSST (R-2701): community links (https://psst.pro/c/…) — builder and parser.
//

import Foundation
@testable import PsstLinks
import Testing

struct CommunityLinkTests {
    @Test
    func buildsByRoomIDWithVia() {
        #expect(PsstLinks.communityPermalink("!Space:psst.pro", via: ["psst.pro"]) == "https://psst.pro/c/!Space:psst.pro?via=psst.pro")
    }

    @Test
    func buildsByAliasWithViaAndEncodedHash() {
        #expect(PsstLinks.communityPermalink("#club:psst.pro", via: ["psst.pro"]) == "https://psst.pro/c/%23club:psst.pro?via=psst.pro")
    }

    @Test
    func rejectsMalformedIdentifiers() {
        #expect(PsstLinks.communityPermalink("club", via: ["psst.pro"]) == nil)
        #expect(PsstLinks.communityPermalink("@alice:psst.pro", via: []) == nil)
    }

    @Test
    func parsesRoomID() {
        let link = PsstLinks.parse("https://psst.pro/c/!Space:psst.pro?via=psst.pro")
        #expect(link == PsstLink(id: .room("!Space:psst.pro"), via: ["psst.pro"], isCommunity: true))
    }

    @Test
    func parsesEncodedAliasAndKeepsVia() {
        let link = PsstLinks.parse("https://psst.pro/c/%23club:psst.pro?via=psst.pro")
        #expect(link == PsstLink(id: .roomAlias("#club:psst.pro"), via: ["psst.pro"], isCommunity: true))
    }

    @Test
    func parsesFragmentAliasAndWWW() {
        #expect(PsstLinks.parse("https://www.psst.pro/c/#club:psst.pro")?.id == .roomAlias("#club:psst.pro"))
        #expect(PsstLinks.parse("https://psst.pro/c/#club:psst.pro")?.isCommunity == true)
        #expect(PsstLinks.parse("https://psst.pro/c/#%23club:psst.pro")?.id == .roomAlias("#club:psst.pro"))
    }

    @Test
    func rejectsEventsAndEmptyPaths() {
        #expect(PsstLinks.parse("https://psst.pro/c/!Space:psst.pro/$evt") == nil)
        #expect(PsstLinks.parse("https://psst.pro/c/") == nil)
    }

    @Test
    func roomLinksStayRoomLinks() {
        // `/r/` to a space opens the community preview too, decided by the room type after the summary is loaded.
        #expect(PsstLinks.parse("https://psst.pro/r/!Space:psst.pro?via=psst.pro")?.isCommunity == false)
    }

    @Test
    func roundTrips() {
        for string in ["https://psst.pro/c/!Space:psst.pro?via=psst.pro", "https://psst.pro/c/%23club:psst.pro?via=psst.pro"] {
            let link = PsstLinks.parse(string)
            #expect(link.flatMap(PsstLinks.permalink(for:)) == string)
        }
    }
}
