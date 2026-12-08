// PSST (R-2701-IOS F): the call diagnostics log shared by the app and the notification service extension.
//
// One JSON object per line in a file of the app group container. Both processes append; neither holds a lock or a file
// coordinator across a suspension point (a process suspended while holding a lock on a shared container file is killed
// by iOS with 0xdead10cc, which is exactly the kind of background termination this log is meant to explain). The file
// is trimmed to the newest `maxEntries` lines when it grows past `maxBytes`; a line racing a trim may be lost, which is
// acceptable for diagnostics.

import Foundation

/// Who wrote an entry.
public enum CallDiagnosticsSource: String, Codable, Sendable {
    /// The notification service extension (decrypts the push, decides ring vs plain notification).
    case nse
    /// The main app (PushKit delegate, CallKit provider, launch).
    case app
    /// The walkie-talkie's push-to-talk system channel (in the app).
    case ptt
}

/// What happened. Raw values are stable: they are stored in the shared file.
public enum CallDiagnosticsEvent: String, Codable, Sendable {
    // NSE
    /// The NSE handled an `m.rtc.notification` and decided (see `details["outcome"]`).
    case nseCallDecision = "nse.call"
    /// The NSE could not decrypt an event (shown as a plain notification) — a call notification may hide behind it.
    case nseUndecrypted = "nse.undecrypted"
    /// The NSE ran out of time and the system showed the original (plain) notification.
    case nseTimeExpired = "nse.timeExpired"

    // App
    /// The app process started (details: application state, launch reasons).
    case appLaunch = "app.launch"
    /// PushKit delivered a VoIP push to the app (details: branch taken).
    case appPushReceived = "app.push"
    /// CallKit answered `reportNewIncomingCall` (details: result, error, milliseconds since the push).
    case appReportResult = "app.report"
    /// PushKit invalidated the VoIP token.
    case appPushTokenInvalidated = "app.pushTokenInvalidated"

    // Push to talk
    /// The channel manager was created (or failed), with the restored channel.
    case pttManager = "ptt.manager"
    /// The system channel was joined / left / failed to join.
    case pttChannel = "ptt.channel"
    /// An incoming call made the walkie-talkie stand down (stop transmitting / leave a stale channel).
    case pttStandDown = "ptt.standDown"
}

public struct CallDiagnosticsEntry: Codable, Equatable, Sendable {
    public var date: Date
    public var source: CallDiagnosticsSource
    public var event: CallDiagnosticsEvent
    public var roomID: String?
    public var details: [String: String]

    public init(date: Date = Date(), source: CallDiagnosticsSource, event: CallDiagnosticsEvent, roomID: String? = nil, details: [String: String] = [:]) {
        self.date = date
        self.source = source
        self.event = event
        self.roomID = roomID
        self.details = details
    }
}

/// Detail keys shared by the writers and the analysis.
public enum CallDiagnosticsKey {
    public static let outcome = "outcome"
    public static let notificationType = "notificationType"
    public static let callIntent = "callIntent"
    public static let hasActiveRoomCall = "hasActiveRoomCall"
    public static let roomKnown = "roomKnown"
    public static let rtcNotificationID = "rtcNotificationID"
    public static let eventID = "eventID"
    public static let ageSeconds = "ageSeconds"
    public static let waitedSeconds = "waitedSeconds"
    public static let error = "error"
    public static let errorDomain = "errorDomain"
    public static let errorCode = "errorCode"
    public static let appState = "appState"
    public static let branch = "branch"
    public static let elapsedMs = "elapsedMs"
    public static let launchReasons = "launchReasons"
    public static let build = "build"
    public static let channel = "channel"
    public static let joinedRoomID = "joinedRoomID"
    public static let isTransmitting = "isTransmitting"
    public static let hasActiveWalkie = "hasActiveWalkie"
    public static let action = "action"
}

/// The NSE outcomes (`details["outcome"]` of `nse.call`).
public enum CallDiagnosticsNSEOutcome: String, Sendable, CaseIterable {
    /// Handed to CallKit (`reportNewIncomingVoIPPushPayload` succeeded); the app should ring.
    case reported
    /// `notification_type` was not `ring` (the caller's client asked for a plain notification).
    case notRing
    /// The room had no active call within the wait.
    case noActiveCall
    /// The room was unknown to the NSE and the notification was too old.
    case tooOld
    /// `reportNewIncomingVoIPPushPayload` threw (iOS refused the call or the app).
    case reportFailed
}

public final class CallDiagnosticsLog: @unchecked Sendable {
    public let fileURL: URL
    public let maxEntries: Int
    public let maxBytes: Int

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "psst.callDiagnostics", qos: .utility)

    // A coder per call: nothing shared between the threads that write.
    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }

    public init(directory: URL, fileName: String = "call-diagnostics.jsonl", maxEntries: Int = 300, maxBytes: Int = 256 * 1024) {
        fileURL = directory.appendingPathComponent(fileName, isDirectory: false)
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    /// Writes the entry before returning (the NSE, whose process may be frozen right after it delivers).
    public func append(_ entry: CallDiagnosticsEntry) {
        guard var line = try? Self.makeEncoder().encode(entry) else { return }
        line.append(0x0A)
        lock.withLock {
            write(line)
        }
    }

    /// Writes the entry on a utility queue (the app: never blocks the main thread, e.g. inside the PushKit delegate).
    public func appendAsync(_ entry: CallDiagnosticsEntry) {
        queue.async { [self] in
            append(entry)
        }
    }

    /// Waits for the asynchronous writes queued so far (tests, and the screen before it reads).
    public func flush() {
        queue.sync { }
    }

    /// Oldest first. Lines that fail to decode (a torn write) are skipped.
    public func entries() -> [CallDiagnosticsEntry] {
        lock.withLock {
            Self.decode(readData())
        }
    }

    public func clear() {
        lock.withLock {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    // MARK: - Private (called with the lock held)

    private func write(_ line: Data) {
        let fileManager = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        if !fileManager.fileExists(atPath: fileURL.path) {
            // Readable while the device is locked after the first unlock (the NSE runs on a locked phone).
            fileManager.createFile(atPath: fileURL.path, contents: nil, attributes: Self.fileAttributes)
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        do {
            let size = try handle.seekToEnd()
            try handle.write(contentsOf: line)
            try handle.close()
            if Int(size) + line.count > maxBytes {
                trim()
            }
        } catch {
            try? handle.close()
        }
    }

    private func trim() {
        let lines = readData().split(separator: 0x0A, omittingEmptySubsequences: true)
        guard lines.count > maxEntries else {
            return
        }
        var kept = Data()
        for line in lines.suffix(maxEntries) {
            kept.append(contentsOf: line)
            kept.append(0x0A)
        }
        try? kept.write(to: fileURL, options: [.atomic])
        try? FileManager.default.setAttributes(Self.fileAttributes, ofItemAtPath: fileURL.path)
    }

    private func readData() -> Data {
        (try? Data(contentsOf: fileURL)) ?? Data()
    }

    static func decode(_ data: Data) -> [CallDiagnosticsEntry] {
        let decoder = makeDecoder()
        return data.split(separator: 0x0A, omittingEmptySubsequences: true).compactMap { line in
            try? decoder.decode(CallDiagnosticsEntry.self, from: Data(line))
        }
    }

    private static var fileAttributes: [FileAttributeKey: Any] {
        #if os(iOS)
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        [:]
        #endif
    }
}
