// PSST (L2-E): the two clears.
//
// Only for me: cutoff = the room's newest event (server timestamp, so the phone's clock doesn't matter) → room
// account data marker + index entry → applied locally (timeline, room list, search index hide / drop it).
// For everyone: the same marker first (the history disappears here at once), then every event before the cutoff that
// may be redacted (planner + power levels) is redacted, newest first, in batches; HTTP 429 waits `retry_after_ms`.
// The job is persisted, so a clear interrupted by the app being closed continues at the next start (already redacted
// events are skipped, the cutoff stays the same).
import Foundation

public struct HistoryRedactionProgress: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// Paging back through the history (events looked at so far).
        case scanning(seen: Int)
        case redacting
        /// The server asked to slow down.
        case waitingForServer(seconds: Int)
        case finished
    }

    public var phase: Phase
    public var total: Int
    public var done: Int
    /// Not allowed / failed.
    public var failed: Int

    public init(phase: Phase, total: Int = 0, done: Int = 0, failed: Int = 0) {
        self.phase = phase
        self.total = total
        self.done = done
        self.failed = failed
    }

    public var fraction: Double {
        total > 0 ? min(1, Double(done + failed) / Double(total)) : 0
    }
}

/// A persisted "for everyone" job.
public struct HistoryRedactionJob: Codable, Equatable, Sendable {
    public var roomID: String
    public var cutoff: UInt64
    public var includeOthers: Bool
    public var ownMessages: Bool

    public init(roomID: String, cutoff: UInt64, includeOthers: Bool, ownMessages: Bool) {
        self.roomID = roomID
        self.cutoff = cutoff
        self.includeOthers = includeOthers
        self.ownMessages = ownMessages
    }
}

public final class HistoryRedactionJobStore: @unchecked Sendable {
    public static let shared = HistoryRedactionJobStore(defaults: .standard)
    private static let key = "psstHistoryRedactionJobs"
    private let lock = NSLock()
    private let defaults: UserDefaults?
    private var jobs: [String: HistoryRedactionJob]

    public init(defaults: UserDefaults?) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.key), let decoded = try? JSONDecoder().decode([String: HistoryRedactionJob].self, from: data) {
            jobs = decoded
        } else {
            jobs = [:]
        }
    }

    public var pending: [HistoryRedactionJob] {
        lock.withLock { Array(jobs.values) }
    }

    public func save(_ job: HistoryRedactionJob) {
        let snapshot = lock.withLock { jobs[job.roomID] = job; return jobs }
        persist(snapshot)
    }

    public func remove(roomID: String) {
        let snapshot = lock.withLock { jobs[roomID] = nil; return jobs }
        persist(snapshot)
    }

    private func persist(_ snapshot: [String: HistoryRedactionJob]) {
        guard let defaults else { return }
        if let data = try? JSONEncoder().encode(snapshot) { defaults.set(data, forKey: Self.key) }
    }
}

public enum HistoryClearError: Error, Equatable, Sendable {
    /// No connection / no session: the marker must reach the server, otherwise the other devices would keep showing it.
    case offline
    case server(String)
}

public final class HistoryClearService: Sendable {
    public typealias Sleeper = @Sendable (_ milliseconds: UInt64) async -> Void

    private let server: HistoryServer
    private let store: HistoryCutoffStore
    private let jobs: HistoryRedactionJobStore
    private let ownUserID: String
    private let sleep: Sleeper
    /// Pause between batches (ms), to stay below the server's message rate limit.
    private let batchPause: UInt64
    private let pageSize: Int

    public init(server: HistoryServer, ownUserID: String, store: HistoryCutoffStore = .shared, jobs: HistoryRedactionJobStore = .shared,
                batchPause: UInt64 = 1000, pageSize: Int = 100,
                sleep: @escaping Sleeper = { try? await Task.sleep(nanoseconds: $0 * 1_000_000) }) {
        self.server = server
        self.ownUserID = ownUserID
        self.store = store
        self.jobs = jobs
        self.batchPause = batchPause
        self.pageSize = pageSize
        self.sleep = sleep
    }

    // MARK: - Markers

    /// Only for me. Returns the marker that was set.
    @discardableResult
    public func clearForMe(roomID: String) async throws -> HistoryClearedMarker {
        let latest: HistoryEventSummary?
        do {
            latest = try await retrying { try await self.server.latestEvent(roomID: roomID) }
        } catch {
            throw Self.map(error)
        }
        // An empty room (cannot really happen: there is always m.room.create) clears up to now.
        let marker = HistoryClearedMarker(clearedBeforeTimestamp: latest?.timestamp ?? HistoryClearedMarker.milliseconds(Date()),
                                          clearedBeforeEventID: latest?.eventID)
        try await publish(roomID: roomID, marker: marker)
        return marker
    }

    /// Writes the marker (room account data, then the index) and applies it locally.
    public func publish(roomID: String, marker: HistoryClearedMarker) async throws {
        do {
            let existing = try? await server.roomMarker(roomID: roomID)
            let merged = marker.merged(with: existing)
            try await retrying { try await self.server.setRoomMarker(roomID: roomID, marker: merged) }
            store.apply(roomID: roomID, marker: merged)
            // The index is only a hint for other devices: a failure here doesn't undo the clear.
            if var index = try? await server.index(), index.record(roomID: roomID, marker: merged) {
                let updated = index
                try? await retrying { try await self.server.setIndex(updated) }
            }
        } catch {
            throw Self.map(error)
        }
    }

    /// Reads the room's marker from the server (room opened) and applies it. Offline: what is stored stays.
    public func refresh(roomID: String) async {
        if let marker = try? await server.roomMarker(roomID: roomID) {
            store.apply(roomID: roomID, marker: marker)
        }
    }

    /// Reads the index (app start) and applies every entry.
    public func refreshIndex() async {
        guard let index = try? await server.index() else { return }
        for (roomID, marker) in index.rooms {
            store.apply(roomID: roomID, marker: marker)
        }
    }

    // MARK: - For everyone

    /// Sets the marker, then redacts. `progress` is called on an arbitrary thread.
    public func clearForEveryone(roomID: String, scope: RedactionScope,
                                 progress: @escaping @Sendable (HistoryRedactionProgress) -> Void) async throws -> HistoryRedactionProgress {
        let marker = try await clearForMe(roomID: roomID)
        let job = HistoryRedactionJob(roomID: roomID, cutoff: marker.clearedBeforeTimestamp,
                                      includeOthers: scope.includesOthers, ownMessages: scope.ownMessages)
        jobs.save(job)
        return try await run(job, progress: progress)
    }

    /// Runs (or resumes) a job until every planned redaction was sent.
    public func run(_ job: HistoryRedactionJob, progress: @escaping @Sendable (HistoryRedactionProgress) -> Void) async throws -> HistoryRedactionProgress {
        let scope = RedactionScope(ownMessages: job.ownMessages,
                                   others: job.includeOthers ? .included : .notOneToOne)
        var state = HistoryRedactionProgress(phase: .scanning(seen: 0))
        progress(state)

        // 1. Collect the events to redact (envelopes only), newest first.
        var planned: [String] = []
        var seen = 0
        var from: String?
        var seenIDs = Set<String>()
        repeat {
            try Task.checkCancellation()
            let page: HistoryMessagesPage
            do {
                let token = from
                let snapshot = state
                page = try await retrying(progress: { seconds in
                    var waiting = snapshot
                    waiting.phase = .waitingForServer(seconds: seconds)
                    progress(waiting)
                }) { try await self.server.messages(roomID: job.roomID, from: token, limit: self.pageSize) }
            } catch {
                throw Self.map(error)
            }
            seen += page.events.count
            for eventID in RedactionPlanner.plan(page.events, ownUserID: ownUserID, scope: scope, cutoff: job.cutoff)
                where seenIDs.insert(eventID).inserted {
                planned.append(eventID)
            }
            state.phase = .scanning(seen: seen)
            progress(state)
            from = page.end
        } while from != nil

        // 2. Redact in batches.
        state = HistoryRedactionProgress(phase: .redacting, total: planned.count)
        progress(state)
        for (batchIndex, batch) in RedactionPlanner.batches(planned).enumerated() {
            if batchIndex > 0 { await sleep(batchPause) }
            for eventID in batch {
                try Task.checkCancellation()
                do {
                    let snapshot = state
                    let outcome = try await retrying(progress: { seconds in
                        var waiting = snapshot
                        waiting.phase = .waitingForServer(seconds: seconds)
                        progress(waiting)
                    }) { try await self.server.redact(roomID: job.roomID, eventID: eventID, transactionID: "psst-hc-\(UUID().uuidString)", reason: nil) }
                    switch outcome {
                    case .redacted, .notFound: state.done += 1
                    case .forbidden: state.failed += 1
                    }
                } catch let error as CancellationError {
                    throw error
                } catch {
                    if case HistoryServerError.noSession = error { throw HistoryClearError.offline }
                    if error is URLError { throw HistoryClearError.offline }
                    state.failed += 1
                }
                state.phase = .redacting
                progress(state)
            }
        }

        jobs.remove(roomID: job.roomID)
        state.phase = .finished
        progress(state)
        return state
    }

    // MARK: - Helpers

    /// Retries on HTTP 429 (waiting what the server asked for, at most 60 s per wait, up to 20 times).
    private func retrying<T: Sendable>(progress: (@Sendable (Int) -> Void)? = nil, _ operation: @Sendable () async throws -> T) async throws -> T {
        var attempts = 0
        while true {
            do {
                return try await operation()
            } catch HistoryServerError.rateLimited(let retryAfter) {
                attempts += 1
                guard attempts <= 20 else { throw HistoryServerError.rateLimited(retryAfterMilliseconds: retryAfter) }
                let wait = min(retryAfter, 60_000)
                progress?(Int((Double(wait) / 1000).rounded(.up)))
                await sleep(wait)
            }
        }
    }

    static func map(_ error: Error) -> HistoryClearError {
        switch error {
        case let error as HistoryClearError: return error
        case HistoryServerError.noSession: return .offline
        case is URLError: return .offline
        case HistoryServerError.http(let status, let errcode): return .server(errcode ?? "HTTP \(status)")
        case HistoryServerError.rateLimited: return .server("M_LIMIT_EXCEEDED")
        default: return .server(String(describing: error))
        }
    }
}
