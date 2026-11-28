//
// PSST (L2-D): psst lab — room details rows for the scheduled messages of this chat and the local search in it.
//

import Compound
import PsstTools
import SwiftUI

struct PsstToolsRoomSection: View {
    let roomID: String
    @ObservedObject var engine: ScheduledMessagesEngine

    var body: some View {
        Section {
            ListRow(label: .default(title: PsstTools.tr("tools_scheduled_in_chat", engine.messages(roomID: roomID).count), icon: \.time),
                    kind: .button { PsstToolsBridge.shared.presentScheduledList(roomID: roomID) })
            ListRow(label: .default(title: PsstTools.tr("tools_search_in_chat"), icon: \.search),
                    kind: .button { PsstToolsBridge.shared.presentSearch(roomID: roomID) })
        } header: {
            Text(PsstTools.tr("tools_section_header"))
                .compoundListSectionHeader()
        } footer: {
            Text(PsstTools.tr("tools_section_footer"))
                .compoundListSectionFooter()
        }
    }
}
