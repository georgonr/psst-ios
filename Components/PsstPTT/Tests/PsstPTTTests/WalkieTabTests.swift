// PSST (R-2701-IOS C): the „Vysielačka“ tab shows „+ Nová vysielačka“ at the top with the three kinds of the choice
// sheet as its subtitle.
import Foundation
@testable import PsstPTT
import Testing

@Suite struct WalkieTabTests {
    @Test func createSubtitleListsTheThreeKindsInSheetOrder() {
        let kinds = PsstWalkieList.createKinds.components(separatedBy: " · ")
        #expect(kinds == [pttTr("walkie_kind_direct"), pttTr("walkie_kind_group"), pttTr("walkie_kind_community")])
        #expect(kinds.allSatisfy { !$0.isEmpty && !$0.hasPrefix("walkie_") })
    }
}
