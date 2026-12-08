//
// PSST (R-2701-IOS F): Settings → „Upozornenia a hovory“ → „Diagnostika hovorov“.
//
// What happened to the recent incoming calls end to end — the notification service extension's verdict (ring through
// CallKit or a plain notification, and why), the PushKit push in the app and CallKit's answer — plus the walkie-talkie's
// push-to-talk channel. The findings and the raw log come from the shared log (PsstCallDiag, Components/PsstCallDiagnostics);
// everything is copyable as text for a bug report.
//

import PsstCallDiagnostics
import PsstPTT
import SwiftUI
import UIKit

struct PsstCallDiagnosticsScreen: View {
    @State private var entries: [CallDiagnosticsEntry] = []
    @State private var findings: [CallDiagnosisFinding] = []
    @State private var copied = false
    @State private var confirmsClear = false

    private static let entryLimit = 150

    var body: some View {
        Form {
            Section {
                Text(PsstL10n.tr("psst_calldiag_intro"))
                    .font(.compound.bodySM)
                    .foregroundColor(.compound.textSecondary)
            }

            Section {
                if findings.isEmpty {
                    Text(PsstL10n.tr("psst_calldiag_no_calls"))
                        .font(.compound.bodyMD)
                        .foregroundColor(.compound.textSecondary)
                }
                ForEach(Array(findings.enumerated()), id: \.offset) { _, finding in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(Self.timeText(finding.date), systemImage: Self.symbol(finding.severity))
                            .font(.compound.bodySMSemibold)
                            .foregroundColor(Self.color(finding.severity))
                        Text(finding.text)
                            .font(.compound.bodySM)
                            .foregroundColor(.compound.textPrimary)
                        if let roomID = finding.roomID {
                            Text(roomID)
                                .font(.caption2.monospaced())
                                .foregroundColor(.compound.textSecondary)
                        }
                    }
                    .textSelection(.enabled)
                }
            } header: {
                Text(PsstL10n.tr("psst_calldiag_findings"))
            }

            Section {
                ForEach(Self.stateLines(), id: \.self) { line in
                    Text(line)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            } header: {
                Text(PsstL10n.tr("psst_calldiag_state"))
            }

            Section {
                ForEach(Array(entries.suffix(Self.entryLimit).reversed().enumerated()), id: \.offset) { _, entry in
                    Text(CallDiagnosticsReport.line(entry, formatter: Self.formatter))
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                }
            } header: {
                Text(PsstL10n.tr("psst_calldiag_log"))
            }

            Section {
                Button(copied ? PsstL10n.tr("psst_calldiag_copied") : PsstL10n.tr("psst_calldiag_copy")) {
                    UIPasteboard.general.string = reportText()
                    copied = true
                }
                .accessibilityIdentifier("psst_calldiag-copy")
                Button(PsstL10n.tr("psst_calldiag_clear"), role: .destructive) {
                    confirmsClear = true
                }
                .accessibilityIdentifier("psst_calldiag-clear")
            }
        }
        .compoundList()
        .navigationTitle(PsstL10n.tr("psst_calldiag_title"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { reload() }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            reload()
        }
        .confirmationDialog(PsstL10n.tr("psst_calldiag_clear"), isPresented: $confirmsClear, titleVisibility: .visible) {
            Button(PsstL10n.tr("psst_calldiag_clear"), role: .destructive) {
                PsstCallDiag.log.clear()
                reload()
            }
        }
    }

    // MARK: - Private

    private func reload() {
        PsstCallDiag.log.flush()
        entries = PsstCallDiag.log.entries()
        findings = CallDiagnosis.findings(entries)
        copied = false
    }

    private func reportText() -> String {
        let header = ["psst \(InfoPlistReader.main.bundleShortVersionString) (\(InfoPlistReader.main.bundleVersion)) · iOS \(UIDevice.current.systemVersion) · \(Self.formatter.string(from: Date()))",
                      PsstL10n.tr("psst_calldiag_title")] + Self.stateLines()
        return CallDiagnosticsReport.text(entries: entries, header: header)
    }

    /// The walkie-talkie's push-to-talk state right now.
    private static func stateLines() -> [String] {
        let channel = PsstPTTSystemChannel.shared
        let walkie = PsstPTTService.shared.active
        return ["ptt.manager=\(channel.isAvailable ? "ready" : "none")",
                "ptt.joinedRoom=\(channel.joinedRoomID ?? "none")",
                "ptt.transmitting=\(channel.isTransmitting)",
                "ptt.walkie=\(walkie.map { "\($0.pttRoomID) \($0.connection)" } ?? "none")"]
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    private static func timeText(_ date: Date) -> String {
        formatter.string(from: date)
    }

    private static func symbol(_ severity: CallDiagnosisFinding.Severity) -> String {
        switch severity {
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .problem: "xmark.octagon.fill"
        }
    }

    private static func color(_ severity: CallDiagnosisFinding.Severity) -> Color {
        switch severity {
        case .ok: .green
        case .warning: .orange
        case .problem: .red
        }
    }
}
