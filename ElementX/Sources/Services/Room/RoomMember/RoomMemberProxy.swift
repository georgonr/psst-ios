//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRustSDK
import PsstContacts

final nonisolated class RoomMemberProxy: RoomMemberProxyProtocol {
    private let member: RoomMember
    
    init(member: RoomMember) {
        self.member = member
    }
    
    var userID: String {
        member.userId
    }
    
    /// PSST (L2-F): my custom name for this person if I set one (PsstContacts, only on my devices).
    var displayName: String? {
        PsstNicknameStore.shared.displayName(for: member.userId, original: member.displayName)
    }
    
    /// PSST (L2-F): the name the person chose — for anything that leaves the device (mention text in a message).
    var psstOriginalDisplayName: String? {
        member.displayName
    }
    
    var disambiguatedDisplayName: String? {
        guard let displayName else {
            return nil
        }
        
        // PSST (L2-F): a custom name is unambiguous by choice.
        let isAmbiguous = member.isNameAmbiguous && displayName == member.displayName
        return isAmbiguous ? "\(displayName) (\(userID))" : displayName
    }
    
    var avatarURL: URL? {
        member.avatarUrl.flatMap(URL.init(string:))
    }
    
    var status: UserStatus {
        UserStatus(rustStatus: member.status, rustCall: member.call)
    }
    
    var membership: MembershipState {
        member.membership
    }
    
    var membershipChangeReason: String? {
        member.membershipChangeReason
    }
    
    var isIgnored: Bool {
        member.isIgnored
    }
    
    var powerLevel: RoomPowerLevel {
        .init(rustPowerLevel: member.powerLevel)
    }
    
    // periphery:ignore - might be useful to have
    var isServiceMember: Bool {
        member.isServiceMember
    }
}
