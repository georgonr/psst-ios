//
// PSST (R-2701-IOS F): call diagnostics — the NSE verdict, the shared log and the findings.
//

import Foundation
@testable import PsstCallDiagnostics
import Testing

struct CallRingDecisionTests {
    @Test
    func notRingNeverRings() {
        #expect(CallRingDecision.verdict(isRing: false, roomKnown: true, hasActiveRoomCall: true, ageSeconds: 0, maxAgeSeconds: 10) == .notify(.notRing))
        #expect(CallRingDecision.verdict(isRing: false, roomKnown: false, hasActiveRoomCall: false, ageSeconds: 0, maxAgeSeconds: 10) == .notify(.notRing))
    }

    @Test
    func knownRoomNeedsActiveCall() {
        #expect(CallRingDecision.verdict(isRing: true, roomKnown: true, hasActiveRoomCall: true, ageSeconds: 999, maxAgeSeconds: 10) == .report)
        #expect(CallRingDecision.verdict(isRing: true, roomKnown: true, hasActiveRoomCall: false, ageSeconds: 0, maxAgeSeconds: 10) == .notify(.noActiveCall))
    }

    @Test
    func unknownRoomUsesAge() {
        #expect(CallRingDecision.verdict(isRing: true, roomKnown: false, hasActiveRoomCall: false, ageSeconds: 3, maxAgeSeconds: 10) == .report)
        #expect(CallRingDecision.verdict(isRing: true, roomKnown: false, hasActiveRoomCall: false, ageSeconds: -3, maxAgeSeconds: 10) == .report)
        #expect(CallRingDecision.verdict(isRing: true, roomKnown: false, hasActiveRoomCall: true, ageSeconds: 10, maxAgeSeconds: 10) == .notify(.tooOld))
    }

    @Test
    func errorTexts() {
        let dnd = CallKitErrorText.describe(domain: "com.apple.CallKit.error.incomingcall", code: 3, description: "x")
        #expect(dnd.contains("Nerušiť"))
        let client = CallKitErrorText.describe(domain: "com.apple.CallKit.error.notificationserviceextension", code: 1, description: "y")
        #expect(client.contains("invalidClientProcess"))
        #expect(CallKitErrorText.describe(domain: "Other", code: 7, description: "z") == "Other 7: z")
    }
}

struct CallDiagnosticsLogTests {
    private func makeLog(maxEntries: Int = 300, maxBytes: Int = 256 * 1024) -> CallDiagnosticsLog {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("psst-call-diag-\(UUID().uuidString)", isDirectory: true)
        return CallDiagnosticsLog(directory: directory, maxEntries: maxEntries, maxBytes: maxBytes)
    }

    @Test
    func appendsAndReadsBack() {
        let log = makeLog()
        defer { log.clear() }
        let date = Date(timeIntervalSince1970: 1_800_000_000.123)
        log.append(.init(date: date, source: .nse, event: .nseCallDecision, roomID: "!a:x", details: ["outcome": "reported"]))
        log.appendAsync(.init(date: date.addingTimeInterval(1), source: .app, event: .appPushReceived, roomID: "!a:x"))
        log.flush()
        let entries = log.entries()
        #expect(entries.count == 2)
        #expect(entries[0].event == .nseCallDecision)
        #expect(entries[0].details["outcome"] == "reported")
        #expect(abs(entries[0].date.timeIntervalSince(date)) < 0.002)
        #expect(entries[1].source == .app)
    }

    @Test
    func skipsTornLines() throws {
        let log = makeLog()
        defer { log.clear() }
        log.append(.init(source: .app, event: .appLaunch))
        let handle = try FileHandle(forWritingTo: log.fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"date\":12".utf8))
        try handle.close()
        log.append(.init(source: .app, event: .appLaunch))
        // The torn line and the next one share a line: only the first entry survives intact.
        #expect(log.entries().count >= 1)
    }

    @Test
    func trimsToNewest() {
        let log = makeLog(maxEntries: 5, maxBytes: 600)
        defer { log.clear() }
        for index in 0..<40 {
            log.append(.init(source: .app, event: .appLaunch, details: ["n": "\(index)"]))
        }
        let entries = log.entries()
        #expect(entries.count <= 40)
        #expect(entries.count < 40)
        #expect(entries.last?.details["n"] == "39")
    }

    @Test
    func clearRemovesEverything() {
        let log = makeLog()
        log.append(.init(source: .app, event: .appLaunch))
        log.clear()
        #expect(log.entries().isEmpty)
    }
}

struct CallDiagnosisTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func nse(_ outcome: CallDiagnosticsNSEOutcome, at offset: TimeInterval = 0, extra: [String: String] = [:]) -> CallDiagnosticsEntry {
        var details = ["outcome": outcome.rawValue, "rtcNotificationID": "$ev"]
        details.merge(extra) { $1 }
        return .init(date: start.addingTimeInterval(offset), source: .nse, event: .nseCallDecision, roomID: "!r:x", details: details)
    }

    private func push(at offset: TimeInterval, branch: String = "ringing", id: String = "$ev") -> CallDiagnosticsEntry {
        .init(date: start.addingTimeInterval(offset), source: .app, event: .appPushReceived, roomID: "!r:x",
              details: ["branch": branch, "rtcNotificationID": id, "appState": "background"])
    }

    private func report(at offset: TimeInterval, error: String? = nil) -> CallDiagnosticsEntry {
        var details = ["rtcNotificationID": "$ev", "elapsedMs": "12"]
        details["error"] = error
        return .init(date: start.addingTimeInterval(offset), source: .app, event: .appReportResult, roomID: "!r:x", details: details)
    }

    @Test
    func ringingEndToEnd() {
        let findings = CallDiagnosis.findings([nse(.reported), push(at: 1), report(at: 1.1)])
        #expect(findings.count == 1)
        #expect(findings[0].severity == .ok)
        #expect(findings[0].text.contains("12 ms"))
    }

    @Test
    func handedOverButAppNeverGotThePush() {
        let launch = CallDiagnosticsEntry(date: start.addingTimeInterval(0.5), source: .app, event: .appLaunch)
        let findings = CallDiagnosis.findings([nse(.reported), launch])
        #expect(findings[0].severity == .problem)
        #expect(findings[0].text.contains("spadla alebo zamrzla"))
        let noLaunch = CallDiagnosis.findings([nse(.reported)])
        #expect(noLaunch[0].text.contains("ani spustenie"))
    }

    @Test
    func pushOfAnotherCallDoesNotMatch() {
        let findings = CallDiagnosis.findings([nse(.reported), push(at: 1, id: "$other")])
        #expect(findings[0].severity == .problem)
    }

    @Test
    func pushTooLateDoesNotMatch() {
        let findings = CallDiagnosis.findings([nse(.reported), push(at: CallDiagnosis.pushMatchWindow + 5)])
        #expect(findings[0].severity == .problem)
    }

    @Test
    func callKitRefused() {
        let findings = CallDiagnosis.findings([nse(.reported), push(at: 1), report(at: 1.2, error: "Nerušiť")])
        #expect(findings[0].text.contains("CallKit hovor odmietol: Nerušiť"))
    }

    @Test
    func busyBranch() {
        let findings = CallDiagnosis.findings([nse(.reported), push(at: 1, branch: "busy")])
        #expect(findings[0].text.contains("(busy)"))
    }

    @Test
    func nseFallbacksAreNamed() {
        #expect(CallDiagnosis.findings([nse(.notRing, extra: ["notificationType": "notification"])])[0].text.contains("notification_type=notification"))
        #expect(CallDiagnosis.findings([nse(.noActiveCall, extra: ["waitedSeconds": "5.0"])])[0].text.contains("5.0 s"))
        #expect(CallDiagnosis.findings([nse(.reportFailed, extra: ["error": "boom"])])[0].text.contains("boom"))
        #expect(CallDiagnosis.findings([nse(.tooOld, extra: ["ageSeconds": "42"])])[0].text.contains("42 s"))
    }

    @Test
    func newestFirstAndExtras() {
        let undecrypted = CallDiagnosticsEntry(date: start.addingTimeInterval(100), source: .nse, event: .nseUndecrypted, roomID: "!r:x")
        let findings = CallDiagnosis.findings([nse(.notRing, at: 0), nse(.noActiveCall, at: 50), undecrypted])
        #expect(findings.count == 3)
        #expect(findings[0].text.contains("aktívny hovor"))
        #expect(findings[2].text.contains("dešifrovať 1"))
    }

    @Test
    func reportText() {
        let text = CallDiagnosticsReport.text(entries: [nse(.reported), push(at: 1), report(at: 1.1)],
                                              header: ["psst 27.01.0 (15)"],
                                              timeZone: TimeZone(identifier: "UTC")!)
        #expect(text.hasPrefix("psst 27.01.0 (15)"))
        #expect(text.contains("[OK] 2027-01-15 08:00:00.000 !r:x"))
        #expect(text.contains("app.report room=!r:x elapsedMs=12 rtcNotificationID=$ev"))
        // Newest first in the raw log.
        let reportIndex = text.range(of: "app.report")!.lowerBound
        let nseIndex = text.range(of: "nse.call")!.lowerBound
        #expect(reportIndex < nseIndex)
    }
}
