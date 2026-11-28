//
// PSST (D111): the one documented exception to "psst never generates matrix.to links".
//
// SPDX-License-Identifier: AGPL-3.0-only
//
// Mention pills inserted by the composer keep a matrix.to href INSIDE the message's formatted_body (invisible to
// users; the pill shows the name, and psst renders matrix.to and psst.pro hrefs as pills alike). Reason: the rich
// text editor (matrix-rich-text-editor 2.42.1, crate matrix_mentions, `parse_matrix_id`) recognises a mention only
// if its URL parses as a ruma `MatrixUri` or `MatrixToUri` (the `custom-matrix-urls` fallback only splits on `/#/`,
// so https://psst.pro/u/@alice:psst.pro is not recognised). With a psst.pro href the editor would insert a plain
// link instead of a mention: no pill in the composer and no `m.mentions` entry, i.e. the mentioned user would not
// be notified. The plain (non-rich) composer uses the same href so drafts restore identically in both modes and
// every Matrix client recognises the mention. This file is on the matrix.to gate's allowlist.

import Foundation

public extension PsstLinks {
    /// The href of a mention pill in the composer / formatted_body (matrix.to, see the file header).
    /// Returns nil for a malformed user ID or alias.
    static func composerMentionHref(for link: PsstLink) -> String? {
        guard link.isValid else { return nil }
        switch link.id {
        case .user(let id), .roomAlias(let id), .room(let id):
            return "https://matrix.to/#/" + encodeSegment(id)
        case .eventOnRoomID, .eventOnRoomAlias:
            return nil
        }
    }

    static func composerMentionHref(userID: String) -> String? {
        composerMentionHref(for: .user(userID))
    }

    static func composerMentionHref(roomAlias: String) -> String? {
        composerMentionHref(for: .roomAlias(roomAlias))
    }
}
