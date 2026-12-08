// PSST (R-2701-IOS B): how the floor leaves this device.
//
// Every take / release goes out twice, as the same `eu.macet.psst.ptt_floor` content:
//   - plain: an unencrypted timeline event in the PTT room (`PUT /send`, not through the SDK, which encrypts
//     everything in an encrypted room). No megolm, so no device verification check can block it. Android and web
//     27.01 read it already (they read the event type from the sync, encrypted or not).
//   - encrypted: the old way (the SDK's sendRaw), best effort, for clients that only trust encrypted events.
// A take counts as sent when either copy went out (the wake push follows the first one); it fails — and the
// transmission stops, nobody would know who talks — only when both failed. An encrypted copy refused because the own
// account has unverified devices only raises the „neoverené zariadenie“ notice.
//
// What the server (and anyone with its database) sees of the plain copy: the PTT room, the sender, the time and the
// content `{"action":"take"|"release","seq":N,"version":1}`. The sender and time of floor events were visible already
// (D133); new is only the action and the seq. LiveKit sees nothing of it.
import Foundation

public final class PsstPTTFloorDelivery {
    public enum Channel: String, Sendable {
        case plain
        case encrypted
    }

    public enum Effect: Equatable, Sendable {
        /// The first copy of a take went out: wake the other iPhones now.
        case wake(seq: Int)
        /// Neither copy of the take went out. `errorText` is the plain copy's error, then ` | ` and the encrypted one's.
        case takeFailed(seq: Int, errorText: String)
        /// The encrypted copy was refused because of the own account's unverified devices.
        case ownUnsignedDevices(errorText: String)
    }

    private struct TakeState {
        var plain: Bool?
        var encrypted: Bool?
        var woke = false
        var plainError: String?
        var encryptedError: String?
    }

    private var takes: [Int: TakeState] = [:]
    public private(set) var plainSent = 0
    public private(set) var plainFailed = 0
    public private(set) var encryptedSent = 0
    public private(set) var encryptedFailed = 0
    public private(set) var lastError: String?

    private let ownUserID: String

    public init(ownUserID: String) {
        self.ownUserID = ownUserID
    }

    /// What the bar says when neither copy of a take went out: the plain copy's reason. (An encrypted copy refused for
    /// the own unverified devices raises the notice instead; the transmission failed because the plain copy did.)
    public func sendFailure(takeFailedText errorText: String) -> PsstPTTSendFailure {
        let plain = errorText.components(separatedBy: " | ").first ?? errorText
        return PsstPTTSendFailure(errorText: plain, ownUserID: ownUserID)
    }

    /// One copy of a floor event went out (`errorText == nil`) or failed.
    public func record(_ event: PsstPTTFloorEvent, channel: Channel, errorText: String?) -> [Effect] {
        let succeeded = errorText == nil
        switch (channel, succeeded) {
        case (.plain, true): plainSent += 1
        case (.plain, false): plainFailed += 1
        case (.encrypted, true): encryptedSent += 1
        case (.encrypted, false): encryptedFailed += 1
        }
        var effects: [Effect] = []
        if let errorText {
            lastError = "\(channel.rawValue) \(event.action.rawValue): \(errorText.prefix(200))"
            if channel == .encrypted, PsstPTTSendFailure(errorText: errorText, ownUserID: ownUserID) == .ownUnsignedDevice {
                effects.append(.ownUnsignedDevices(errorText: errorText))
            }
        }
        guard event.action == .take else { return effects }

        var state = takes[event.seq] ?? TakeState()
        switch channel {
        case .plain: state.plain = succeeded
        case .encrypted: state.encrypted = succeeded
        }
        if let errorText {
            switch channel {
            case .plain: state.plainError = errorText
            case .encrypted: state.encryptedError = errorText
            }
        }
        if succeeded, !state.woke {
            state.woke = true
            effects.append(.wake(seq: event.seq))
        }
        if state.plain == false, state.encrypted == false {
            let errorText = [state.plainError, state.encryptedError].compactMap { $0 }.joined(separator: " | ")
            effects.append(.takeFailed(seq: event.seq, errorText: errorText))
            takes[event.seq] = nil
        } else if state.plain != nil, state.encrypted != nil {
            takes[event.seq] = nil // both answered, at least one went out
        } else {
            takes[event.seq] = state
        }
        return effects
    }
}
