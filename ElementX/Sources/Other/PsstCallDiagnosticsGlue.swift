//
// PSST (R-2701-IOS F): „Diagnostika hovorov“ — the shared log of the incoming call path, in the app group container so
// the notification service extension and the app write to the same place. Compiled into the app and the NSE
// (NSE/SupportingFiles/target.yml). The logic and the analysis live in Components/PsstCallDiagnostics (`swift test`).
//

import Foundation
import PsstCallDiagnostics

nonisolated enum PsstCallDiag {
    static let log = CallDiagnosticsLog(directory: URL.appGroupContainerDirectory
        .appending(component: "PsstDiagnostics", directoryHint: .isDirectory))

    /// Records an entry. `synchronously` for the NSE, whose process may be frozen right after it delivers; the app writes
    /// on a utility queue so nothing here can delay the PushKit delegate or the main thread.
    static func record(_ source: CallDiagnosticsSource,
                       _ event: CallDiagnosticsEvent,
                       roomID: String? = nil,
                       _ details: [String: String] = [:],
                       synchronously: Bool = false) {
        let entry = CallDiagnosticsEntry(source: source, event: event, roomID: roomID, details: details)
        if synchronously {
            log.append(entry)
        } else {
            log.appendAsync(entry)
        }
    }

    /// The error as „domain code: meaning (description)“ plus its raw domain and code.
    static func details(for error: Error) -> [String: String] {
        let nsError = error as NSError
        return [CallDiagnosticsKey.error: CallKitErrorText.describe(domain: nsError.domain, code: nsError.code, description: nsError.localizedDescription),
                CallDiagnosticsKey.errorDomain: nsError.domain,
                CallDiagnosticsKey.errorCode: String(nsError.code)]
    }
}
