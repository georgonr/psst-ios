// PSST (R-2701-IOS F): turns the call diagnostics log into findings for the „Diagnostika hovorov“ screen: for each
// recent incoming call the NSE saw, what happened end to end (NSE verdict → PushKit in the app → CallKit answer), and
// the most likely cause when it did not ring.

import Foundation

public struct CallDiagnosisFinding: Equatable, Sendable {
    public enum Severity: String, Sendable {
        case ok
        case warning
        case problem
    }

    public var date: Date
    public var roomID: String?
    public var severity: Severity
    public var text: String
}

public enum CallDiagnosis {
    /// How long after the NSE's hand-over the app's PushKit push must arrive to count as the same call.
    public static let pushMatchWindow: TimeInterval = 60

    /// Newest first, at most `limit` calls.
    public static func findings(_ entries: [CallDiagnosticsEntry], limit: Int = 10) -> [CallDiagnosisFinding] {
        let sorted = entries.sorted { $0.date < $1.date }
        let decisions = sorted.filter { $0.event == .nseCallDecision }
        var findings: [CallDiagnosisFinding] = []
        for decision in decisions.suffix(limit).reversed() {
            findings.append(finding(for: decision, in: sorted))
        }
        let undecrypted = sorted.filter { $0.event == .nseUndecrypted }
        if let last = undecrypted.last {
            findings.append(.init(date: last.date, roomID: last.roomID, severity: .warning,
                                  text: "NSE nevedelo dešifrovať \(undecrypted.count) udalostí (naposledy táto). Ak bola medzi nimi pozvánka na hovor, iOS ukáže len obyčajné upozornenie — zariadenie nemá kľúče (overenie relácie, zdieľanie kľúčov u volajúceho)."))
        }
        let expired = sorted.filter { $0.event == .nseTimeExpired }
        if let last = expired.last {
            findings.append(.init(date: last.date, roomID: last.roomID, severity: .warning,
                                  text: "NSE \(expired.count)× nestihlo spracovať push (vypršal čas) — iOS ukázal pôvodné upozornenie."))
        }
        return findings
    }

    static func finding(for decision: CallDiagnosticsEntry, in sorted: [CallDiagnosticsEntry]) -> CallDiagnosisFinding {
        let details = decision.details
        let outcome = details[CallDiagnosticsKey.outcome].flatMap(CallDiagnosticsNSEOutcome.init(rawValue:))
        func make(_ severity: CallDiagnosisFinding.Severity, _ text: String) -> CallDiagnosisFinding {
            .init(date: decision.date, roomID: decision.roomID, severity: severity, text: text)
        }
        switch outcome {
        case .notRing:
            return make(.problem, "Volajúci poslal notification_type=\(details[CallDiagnosticsKey.notificationType] ?? "?") (nie ring) → len upozornenie. Príčina je u volajúceho: miestnosť preňho nie je priamy rozhovor (m.direct), alebo ide o skupinový hovor.")
        case .noActiveCall:
            return make(.problem, "NSE nevidelo v miestnosti aktívny hovor ani po \(details[CallDiagnosticsKey.waitedSeconds] ?? "?") s → len upozornenie (stav hovoru sa nestihol synchronizovať, alebo hovor už skončil).")
        case .tooOld:
            return make(.problem, "Miestnosť NSE nepoznalo a pozvánka bola stará \(details[CallDiagnosticsKey.ageSeconds] ?? "?") s → len upozornenie.")
        case .reportFailed:
            return make(.problem, "iOS odmietol odovzdať hovor aplikácii (reportNewIncomingVoIPPushPayload): \(details[CallDiagnosticsKey.error] ?? "?"). Ak iOS aplikáciu zablokoval pre predchádzajúci pád pri hovore, pomôže až preinštalovanie aplikácie.")
        case .reported:
            return reportedFinding(decision, in: sorted, make: make)
        case nil:
            return make(.warning, "Neznámy výsledok NSE: \(details[CallDiagnosticsKey.outcome] ?? "—")")
        }
    }

    private static func reportedFinding(_ decision: CallDiagnosticsEntry,
                                        in sorted: [CallDiagnosticsEntry],
                                        make: (CallDiagnosisFinding.Severity, String) -> CallDiagnosisFinding) -> CallDiagnosisFinding {
        let rtcID = decision.details[CallDiagnosticsKey.rtcNotificationID]
        let window = decision.date.addingTimeInterval(-1)...decision.date.addingTimeInterval(pushMatchWindow)
        let push = sorted.first { entry in
            guard entry.event == .appPushReceived, window.contains(entry.date) else { return false }
            if let rtcID, let pushID = entry.details[CallDiagnosticsKey.rtcNotificationID] {
                return rtcID == pushID
            }
            return entry.roomID == decision.roomID
        }
        guard let push else {
            let launched = sorted.contains { $0.event == .appLaunch && window.contains($0.date) }
            if launched {
                return make(.problem, "NSE odovzdalo hovor CallKitu a aplikácia sa spustila, ale PushKit push nezaznamenala → aplikácia pravdepodobne spadla alebo zamrzla počas spúšťania na pozadí (Nastavenia → Súkromie → Analytika → Analytické dáta → psst-*.ips).")
            }
            return make(.problem, "NSE odovzdalo hovor CallKitu, ale aplikácia nezaznamenala ani spustenie, ani PushKit push → aplikácia spadla skôr, ako stihla zapisovať, alebo ju iOS nespustil.")
        }
        let branch = push.details[CallDiagnosticsKey.branch] ?? "?"
        guard branch == "ringing" else {
            return make(.problem, "Aplikácia dostala push, ale hovor hneď ukončila (\(branch)) — nezvoní. Iný hovor už zvonil alebo prebiehal, alebo pozvánka vypršala.")
        }
        let report = sorted.first { entry in
            entry.event == .appReportResult && entry.date >= push.date && entry.date <= push.date.addingTimeInterval(pushMatchWindow)
                && (entry.details[CallDiagnosticsKey.rtcNotificationID] == nil || entry.details[CallDiagnosticsKey.rtcNotificationID] == push.details[CallDiagnosticsKey.rtcNotificationID])
        }
        guard let report else {
            return make(.problem, "Aplikácia dostala push a volala CallKit, ale CallKit neodpovedal (aplikácia mohla byť ukončená).")
        }
        if let error = report.details[CallDiagnosticsKey.error] {
            return make(.problem, "CallKit hovor odmietol: \(error)")
        }
        let elapsed = report.details[CallDiagnosticsKey.elapsedMs].map { " za \($0) ms" } ?? ""
        let state = push.details[CallDiagnosticsKey.appState].map { ", aplikácia: \($0)" } ?? ""
        return make(.ok, "Zvonilo cez CallKit (ohlásené\(elapsed)\(state)).")
    }
}

/// The copyable text of the screen.
public enum CallDiagnosticsReport {
    public static func text(entries: [CallDiagnosticsEntry], header: [String], timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"

        var lines = header
        lines.append("")
        lines.append("Zistenia (najnovšie prvé):")
        let findings = CallDiagnosis.findings(entries)
        if findings.isEmpty {
            lines.append("  — zatiaľ žiadny prichádzajúci hovor")
        }
        for finding in findings {
            let mark = switch finding.severity {
            case .ok: "OK"
            case .warning: "POZOR"
            case .problem: "PROBLÉM"
            }
            lines.append("  [\(mark)] \(formatter.string(from: finding.date)) \(finding.roomID ?? "")")
            lines.append("    \(finding.text)")
        }
        lines.append("")
        lines.append("Záznam (najnovšie prvé):")
        for entry in entries.sorted(by: { $0.date > $1.date }) {
            lines.append("  " + line(entry, formatter: formatter))
        }
        return lines.joined(separator: "\n")
    }

    public static func line(_ entry: CallDiagnosticsEntry, formatter: DateFormatter) -> String {
        var parts = [formatter.string(from: entry.date), entry.event.rawValue]
        if let roomID = entry.roomID {
            parts.append("room=\(roomID)")
        }
        for key in entry.details.keys.sorted() {
            parts.append("\(key)=\(entry.details[key] ?? "")")
        }
        return parts.joined(separator: " ")
    }
}
