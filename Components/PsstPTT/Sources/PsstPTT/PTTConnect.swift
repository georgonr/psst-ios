// PSST (WALKIE-FIX 27.01.0): connecting a walkie-talkie never waits without a limit.
//   PsstPTTConnectFailure  why a connect ended without a connection (a clear Slovak / English text for the screen)
//   PsstPTTConnectAttempt  one connect (joining the PTT room + its media) with a 15-second deadline; whatever hangs
//                          underneath (the room join, a token request, the media), the attempt ends by the deadline
//   PsstPTTConnectPolicy   after a failed attempt: try again automatically, or show the failure with „Skúsiť znova“
//
// Before this, a connect that never got its media stayed „Pripája sa…“ for ever (a 30-second timeout only scheduled the
// next try, with an endless backoff), and each try made a new media session while the old one was still being torn down.
import Foundation

// MARK: - Failure

public enum PsstPTTConnectFailure: String, Equatable, Sendable, CaseIterable {
    /// Nothing answered within the limit (network, server or the media layer).
    case timedOut
    /// The walkie-talkie's room could not be joined.
    case roomUnavailable
    /// The voice connection could not be made.
    case mediaFailed
    /// A connected walkie-talkie lost its connection and the automatic tries did not bring it back.
    case connectionLost

    /// The text under the state line („K vysielačke sa nepodarilo pripojiť.“).
    public var message: String {
        switch self {
        case .timedOut:
            return pttTr("ptt_error_timeout", PsstPTTConnectAttempt.limitSeconds)
        case .roomUnavailable:
            return pttTr("ptt_error_room")
        case .mediaFailed:
            return pttTr("ptt_error_media")
        case .connectionLost:
            return pttTr("ptt_error_lost")
        }
    }
}

// MARK: - Attempt

/// One connect with a deadline. ``begin()`` starts the clock; ``succeeded()`` or ``failed(_:)`` end it earlier. When
/// the deadline passes first, the attempt ends as ``PsstPTTConnectFailure/timedOut`` — the operations still running
/// underneath are not awaited (their late results are ignored by the owner, which is no longer connecting).
@MainActor
public final class PsstPTTConnectAttempt {
    public enum Outcome: Equatable, Sendable {
        case connected
        case failed(PsstPTTConnectFailure)
    }

    /// The limit of one connect, from the tap to a working voice connection.
    nonisolated public static let limitSeconds = 15
    nonisolated public static let defaultLimit: Duration = .seconds(limitSeconds)

    public let limit: Duration
    public private(set) var outcome: Outcome?
    /// Called once, when the attempt ends (also by the deadline).
    public var onFinish: ((Outcome) -> Void)?

    private var deadline: Task<Void, Never>?
    private var waiters: [CheckedContinuation<Outcome, Never>] = []
    private var isCancelled = false

    public init(limit: Duration = PsstPTTConnectAttempt.defaultLimit) {
        self.limit = limit
    }

    public var isRunning: Bool {
        deadline != nil && outcome == nil && !isCancelled
    }

    public func begin() {
        guard deadline == nil, outcome == nil, !isCancelled else { return }
        // The deadline counts from this call, not from when the task first runs: the main thread may be busy right
        // after a connect begins (the web view is made, the first network request is set up) — on the iOS simulator
        // that delayed a deadline counted from the task's start by 3 s.
        let end = ContinuousClock.now + limit
        deadline = Task { [weak self] in
            try? await Task.sleep(until: end, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.finish(.failed(.timedOut))
        }
    }

    public func succeeded() {
        finish(.connected)
    }

    public func failed(_ failure: PsstPTTConnectFailure) {
        finish(.failed(failure))
    }

    /// Ends the attempt without an outcome (the user disconnected): nothing is reported, waiters get a timeout.
    public func cancel() {
        guard outcome == nil, !isCancelled else { return }
        isCancelled = true
        deadline?.cancel()
        deadline = nil
        onFinish = nil
        let waiters = waiters
        self.waiters = []
        waiters.forEach { $0.resume(returning: .failed(.timedOut)) }
    }

    /// Waits for the outcome (at the latest the deadline).
    public func result() async -> Outcome {
        if let outcome {
            return outcome
        }
        if isCancelled {
            return .failed(.timedOut)
        }
        return await withCheckedContinuation { waiters.append($0) }
    }

    private func finish(_ outcome: Outcome) {
        guard self.outcome == nil, !isCancelled else { return }
        self.outcome = outcome
        deadline?.cancel()
        let onFinish = onFinish
        self.onFinish = nil
        let waiters = waiters
        self.waiters = []
        onFinish?(outcome)
        waiters.forEach { $0.resume(returning: outcome) }
    }
}

// MARK: - Policy

/// What follows a failed attempt. A connect the user started shows its failure at once (with „Skúsiť znova“); a
/// walkie-talkie that was connected (or is restored in the background) is tried again a few times, then shows it.
public struct PsstPTTConnectPolicy: Equatable, Sendable {
    public static let maxAutomaticRetries = 3

    public enum Decision: Equatable, Sendable {
        case retry
        case giveUp(PsstPTTConnectFailure)
    }

    public let isUserInitiated: Bool
    public private(set) var hasConnected = false
    public private(set) var retries = 0

    public init(isUserInitiated: Bool) {
        self.isUserInitiated = isUserInitiated
    }

    public mutating func connected() {
        hasConnected = true
        retries = 0
    }

    public mutating func failed(_ failure: PsstPTTConnectFailure) -> Decision {
        if isUserInitiated, !hasConnected {
            return .giveUp(failure)
        }
        guard retries < Self.maxAutomaticRetries else {
            return .giveUp(hasConnected ? .connectionLost : failure)
        }
        retries += 1
        return .retry
    }
}
