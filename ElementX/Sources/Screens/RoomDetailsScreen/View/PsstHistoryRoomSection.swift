//
// PSST (L2-E): psst lab — room details row "Clear history" (keeps the chat; Leave stays a separate option below).
//

import Compound
import PsstHistory
import SwiftUI

struct PsstHistoryRoomSection: View {
    let roomID: String

    var body: some View {
        Section {
            ListRow(label: .action(title: PsstHistoryTexts.action, icon: \.delete, role: .destructive),
                    kind: .button { PsstHistoryRouter.shared.presentClearHistory(roomID: roomID) })
        } footer: {
            Text(PsstHistoryTexts.roomDetailsFooter)
                .compoundListSectionFooter()
        }
    }
}
