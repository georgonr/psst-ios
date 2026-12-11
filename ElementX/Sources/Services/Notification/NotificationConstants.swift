//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation

nonisolated enum NotificationConstants {
    enum UserInfoKey {
        static let roomIdentifier = "room_id"
        static let eventIdentifier = "event_id"
        static let eventDate = "event_date"
        static let threadRootEventIdentifier = "thread_root_event_id"
        static let pusherNotificationClientIdentifier = "pusher_notification_client_identifier"
        static let receiverIdentifier = "receiver_id"
        /// PSST (R-2701-IOS2): `{"room_id": <PTT room>, "sender": <user ID>}` of a walkie-talkie invite push.
        static let psstWalkieInvite = "psst_ptt_invite"
    }
    
    enum Category {
        static let message = "message"
        static let invite = "invite"
        /// PSST (R-2701-IOS2): „X ťa volá na vysielačku“ (same value as PsstWalkieInvite.categoryIdentifier).
        static let psstWalkieInvite = "PSST_WALKIE_INVITE"
    }
    
    enum Action {
        static let inlineReply = "inline-reply"
        /// PSST (R-2701-IOS2): „Pripojiť“ on a walkie-talkie invite (same value as PsstWalkieInvite.joinActionIdentifier).
        static let psstWalkieJoin = "PSST_WALKIE_JOIN"
    }
}
