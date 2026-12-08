// PSST (R-2701-IOS F): the NSE's ring-or-notify verdict for an `m.rtc.notification`, as a pure function so every
// fallback has a named reason that is logged (the NSE must never fall back to a plain notification silently).
//
// The rules are Element X's (NotificationHandler.handleCallNotification), unchanged:
//   - only `notification_type: ring` rings;
//   - a room the NSE knows must have an active MatrixRTC call (the NSE waits up to 5 s for it to appear);
//   - a room the NSE doesn't know falls back to the age of the notification (younger than the discard delta).

import Foundation

public enum CallRingVerdict: Equatable, Sendable {
    /// Hand the call to CallKit with `reportNewIncomingVoIPPushPayload`.
    case report
    /// Show a plain notification, for this reason.
    case notify(CallDiagnosticsNSEOutcome)
}

public enum CallRingDecision {
    /// - Parameters:
    ///   - isRing: `notification_type` is `ring`.
    ///   - roomKnown: the NSE's session has the room (so its call state can be read).
    ///   - hasActiveRoomCall: the room's call state after the wait (ignored when the room is unknown).
    ///   - ageSeconds: how old the notification event is.
    ///   - maxAgeSeconds: the discard delta for rooms the NSE doesn't know.
    public static func verdict(isRing: Bool, roomKnown: Bool, hasActiveRoomCall: Bool, ageSeconds: Double, maxAgeSeconds: Double) -> CallRingVerdict {
        guard isRing else {
            return .notify(.notRing)
        }
        if roomKnown {
            return hasActiveRoomCall ? .report : .notify(.noActiveCall)
        }
        return abs(ageSeconds) < maxAgeSeconds ? .report : .notify(.tooOld)
    }
}

/// Plain-language (Slovak) text for the errors CallKit gives the NSE and the app. The domains are CallKit's
/// (`CXErrorDomainIncomingCall`, `CXErrorDomainNotificationServiceExtension`); they are matched as strings so this
/// package needs no CallKit.
public enum CallKitErrorText {
    public static func describe(domain: String, code: Int, description: String) -> String {
        let lowered = domain.lowercased()
        var meaning: String?
        if lowered.contains("notificationserviceextension") {
            switch code {
            case 1: meaning = "iOS neprijal aplikáciu ako VoIP klienta (invalidClientProcess) — aplikácia nemá VoIP/PushKit, alebo ju iOS pre opakované chyby zablokoval"
            case 2: meaning = "NSE nemá oprávnenie com.apple.developer.usernotifications.filtering"
            default: meaning = "neznáma chyba NSE pri odovzdaní hovoru"
            }
        } else if lowered.contains("incomingcall") {
            switch code {
            case 1: meaning = "aplikácia nemá oprávnenie na hovory (unentitled — chýba voip v UIBackgroundModes alebo profil)"
            case 2: meaning = "hovor s týmto UUID už existuje"
            case 3: meaning = "hovor odfiltroval režim Nerušiť / Sústredenie"
            case 4: meaning = "hovor odfiltroval zoznam blokovaných"
            default: meaning = "iOS hovor odmietol"
            }
        }
        let head = "\(domain) \(code)"
        if let meaning {
            return "\(head): \(meaning) (\(description))"
        }
        return "\(head): \(description)"
    }
}
