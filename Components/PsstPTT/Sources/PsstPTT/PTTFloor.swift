// PSST (R-2701 F): floor control of the walkie-talkie — who may talk, as a pure state machine.
//
// Rules (spec F):
//   - press while nobody holds the floor: send take, unmute at once, start tone, „Vysielate“;
//   - press while someone holds it: stay muted, busy tone, „Hovorí <meno>“;
//   - release: mute, send release (same seq), end tone; after 60 s the transmission is released automatically;
//   - holder: the latest take without a matching release, from a user who still has an active RTC membership;
//   - two overlapping takes: the earliest origin_server_ts wins (ties: the smaller user ID); the loser mutes at once,
//     plays the busy tone and sends a release;
//   - receivers play the start / end tones and show „Hovorí <meno>“.
//   - PSST (R-2701-IOS B): iOS sends every take / release twice (unencrypted and, best effort, encrypted), so the same
//     event may arrive twice and in any order across the two copies: a take whose seq was already released is stale.
// The app turns the effects into Matrix events, Element Call mute changes, tones, the wake call and timers.
import Foundation

public enum PsstPTTTone: String, Sendable, CaseIterable {
    case start
    case end
    case busy
}

public enum PsstPTTFloorStatus: Equatable, Sendable {
    case idle
    /// This device holds the floor.
    case transmitting
    /// Someone else holds the floor.
    case speaking(userID: String)
}

public enum PsstPTTFloorEffect: Equatable, Sendable {
    case sendTake(seq: Int)
    case sendRelease(seq: Int)
    case setMicrophone(enabled: Bool)
    case playTone(PsstPTTTone)
    /// `POST /_psst/ptt/wake` (fire and forget).
    case wake
    /// Call ``PsstPTTFloor/autoReleaseFired(seq:now:)`` after the delay.
    case scheduleAutoRelease(seq: Int, after: TimeInterval)
    /// A transmission that the system (PushToTalk) may have begun must end: busy floor or a lost conflict.
    case transmissionDenied
}

/// A floor event as it came from the room timeline (sync), the own remote echo included.
public struct PsstPTTFloorInput: Equatable, Sendable {
    public var senderID: String
    /// `origin_server_ts` in milliseconds.
    public var timestamp: UInt64
    public var event: PsstPTTFloorEvent

    public init(senderID: String, timestamp: UInt64, event: PsstPTTFloorEvent) {
        self.senderID = senderID
        self.timestamp = timestamp
        self.event = event
    }
}

public final class PsstPTTFloor {
    public static let maxTransmission: TimeInterval = 60
    /// A take older than this without a release no longer holds the floor (lost release, crashed client).
    public static let staleTakeMilliseconds: UInt64 = 65_000

    public let ownUserID: String
    public private(set) var status: PsstPTTFloorStatus = .idle

    private struct Take: Equatable {
        let seq: Int
        let timestamp: UInt64
    }

    private struct LocalTransmission {
        let seq: Int
        /// `origin_server_ts` of the own take once its remote echo arrived.
        var serverTimestamp: UInt64?
    }

    /// The latest unreleased take of each user (the own echo included).
    private var takes: [String: Take] = [:]
    /// PSST (R-2701-IOS B): the recently released seqs of each user, with when the release arrived (a release may
    /// overtake the other copy of its take). Not a high-water mark: web counts its seqs from 1 in every session.
    private var released: [String: [Int: Date]] = [:]
    /// How long a release keeps the other copy of its take out.
    public static let releasedMemory: TimeInterval = 120
    /// Users with an active RTC membership in the PTT room; `nil` while unknown (then nobody is filtered out).
    private var participants: Set<String>?
    private var local: LocalTransmission?
    private var lastSeq: Int

    public init(ownUserID: String, initialSeq: Int = 0) {
        self.ownUserID = ownUserID
        lastSeq = initialSeq
    }

    /// The user who holds the floor apart from this device, if any.
    public func remoteHolder(now: Date) -> String? {
        let nowMilliseconds = Self.milliseconds(now)
        return takes
            .filter { userID, take in
                userID != ownUserID
                    && (participants?.contains(userID) ?? true)
                    && take.timestamp + Self.staleTakeMilliseconds > nowMilliseconds
            }
            .min { Self.isEarlier(($0.value.timestamp, $0.key), than: ($1.value.timestamp, $1.key)) }?
            .key
    }

    public var isTransmitting: Bool {
        local != nil
    }

    // MARK: Local button

    /// Button down (in-app button or the system talk button).
    public func press(now: Date) -> [PsstPTTFloorEffect] {
        guard local == nil else { return [] }
        if let holder = remoteHolder(now: now) {
            status = .speaking(userID: holder)
            return [.playTone(.busy), .transmissionDenied]
        }
        lastSeq = max(lastSeq + 1, 1)
        local = LocalTransmission(seq: lastSeq, serverTimestamp: nil)
        status = .transmitting
        return [.sendTake(seq: lastSeq),
                .setMicrophone(enabled: true),
                .playTone(.start),
                .wake,
                .scheduleAutoRelease(seq: lastSeq, after: Self.maxTransmission)]
    }

    /// Button up. Does nothing when this device isn't transmitting (e.g. after a lost conflict).
    public func release(now: Date) -> [PsstPTTFloorEffect] {
        guard let local else { return [] }
        self.local = nil
        updateStatus(now: now, playsTones: false)
        return [.setMicrophone(enabled: false), .sendRelease(seq: local.seq), .playTone(.end)]
    }

    /// PSST (R-2701-UX QA, Q4): the take of [seq] could not be sent — nobody hears this device: stop transmitting at
    /// once (no release goes out, the take never did). Nothing when that transmission already ended.
    public func takeFailed(seq: Int, now: Date) -> [PsstPTTFloorEffect] {
        guard local?.seq == seq else { return [] }
        local = nil
        updateStatus(now: now, playsTones: false)
        return [.setMicrophone(enabled: false), .playTone(.end), .transmissionDenied]
    }

    public func autoReleaseFired(seq: Int, now: Date) -> [PsstPTTFloorEffect] {
        guard local?.seq == seq else { return [] }
        return release(now: now) + [.transmissionDenied]
    }

    /// Disconnecting: an ongoing transmission ends like a release; everything known is forgotten.
    public func reset(now: Date) -> [PsstPTTFloorEffect] {
        let effects: [PsstPTTFloorEffect] = local.map { [.setMicrophone(enabled: false), .sendRelease(seq: $0.seq)] } ?? []
        local = nil
        takes = [:]
        released = [:]
        participants = nil
        status = .idle
        return effects
    }

    // MARK: Room

    public func receive(_ input: PsstPTTFloorInput, now: Date) -> [PsstPTTFloorEffect] {
        let sender = input.senderID
        switch input.event.action {
        case .take:
            if let releasedAt = released[sender]?[input.event.seq], now.timeIntervalSince(releasedAt) < Self.releasedMemory {
                return [] // the late copy of a take already released
            }
            if let existing = takes[sender], existing.seq == input.event.seq, existing.timestamp <= input.timestamp {
                return [] // duplicate delivery
            }
            takes[sender] = Take(seq: input.event.seq, timestamp: input.timestamp)
            if sender == ownUserID {
                guard var local, local.seq == input.event.seq else { return [] }
                local.serverTimestamp = input.timestamp
                self.local = local
            }
        case .release:
            var seqs = (released[sender] ?? [:]).filter { now.timeIntervalSince($0.value) < Self.releasedMemory }
            seqs[input.event.seq] = now
            released[sender] = seqs
            guard takes[sender]?.seq == input.event.seq else { return [] }
            takes[sender] = nil
            if sender == ownUserID { return [] }
        }

        if let lost = resolveConflict(now: now) {
            return lost
        }
        return updateStatus(now: now, playsTones: true)
    }

    public func updateParticipants(_ userIDs: Set<String>, now: Date) -> [PsstPTTFloorEffect] {
        participants = userIDs
        if let lost = resolveConflict(now: now) {
            return lost
        }
        return updateStatus(now: now, playsTones: true)
    }

    /// Re-evaluates stale takes (call it now and then while connected).
    public func tick(now: Date) -> [PsstPTTFloorEffect] {
        updateStatus(now: now, playsTones: true)
    }

    // MARK: Private

    /// While transmitting with a known own server timestamp: an earlier remote take wins, this device loses.
    private func resolveConflict(now: Date) -> [PsstPTTFloorEffect]? {
        guard let local, let ownTimestamp = local.serverTimestamp,
              let holder = remoteHolder(now: now), let holderTake = takes[holder],
              Self.isEarlier((holderTake.timestamp, holder), than: (ownTimestamp, ownUserID)) else {
            return nil
        }
        self.local = nil
        status = .speaking(userID: holder)
        return [.setMicrophone(enabled: false), .playTone(.busy), .sendRelease(seq: local.seq), .transmissionDenied]
    }

    @discardableResult
    private func updateStatus(now: Date, playsTones: Bool) -> [PsstPTTFloorEffect] {
        let previous = status
        if local != nil {
            status = .transmitting
            return []
        }
        status = remoteHolder(now: now).map { .speaking(userID: $0) } ?? .idle
        guard playsTones, status != previous else { return [] }
        switch (previous, status) {
        case (_, .speaking):
            return [.playTone(.start)]
        case (.speaking, .idle):
            return [.playTone(.end)]
        default:
            return []
        }
    }

    static func isEarlier(_ lhs: (UInt64, String), than rhs: (UInt64, String)) -> Bool {
        lhs.0 != rhs.0 ? lhs.0 < rhs.0 : lhs.1 < rhs.1
    }

    static func milliseconds(_ date: Date) -> UInt64 {
        UInt64(max(0, date.timeIntervalSince1970 * 1000))
    }
}

/// PSST (R-2701-UX QA, Q4): why a take could not be sent; shown until dismissed or the next press.
public enum PsstPTTSendFailure: Equatable, Sendable {
    /// This (verified) account has a device it did not sign: the SDK refuses to encrypt (VerifiedUserHasUnsignedDevice).
    case ownUnsignedDevice
    /// Another verified member has a device they did not sign.
    case memberUnsignedDevice
    /// Any other failure (network, room not available).
    case other

    /// Reads the SDK's error text (message and debug details). The details list the users
    /// (`{"@user:server": [...]}`); without them the own account is assumed.
    public init(errorText: String, ownUserID: String) {
        guard errorText.contains("VerifiedUserHasUnsignedDevice") || errorText.range(of: "unsigned device", options: .caseInsensitive) != nil else {
            self = .other
            return
        }
        let users = Self.userIDs(in: errorText)
        self = users.isEmpty || users.contains(ownUserID) ? .ownUnsignedDevice : .memberUnsignedDevice
    }

    public var message: String {
        switch self {
        case .ownUnsignedDevice: pttTr("ptt_send_failed_own_unsigned_device")
        case .memberUnsignedDevice: pttTr("ptt_send_failed_member_unsigned_device")
        case .other: pttTr("ptt_send_failed")
        }
    }

    private static func userIDs(in text: String) -> Set<String> {
        guard let regex = try? NSRegularExpression(pattern: #""(@[^"\\\s:]+:[^"\\\s]+)\\?""#) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return Set(regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        })
    }
}
