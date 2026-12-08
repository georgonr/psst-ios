// swift-tools-version: 6.0
// PSST (R-2701-IOS F): „Diagnostika hovorov“ — what the notification service extension decided for an incoming call
// (ring through CallKit or a plain notification, and why), what the app's PushKit delegate received and what CallKit
// answered, and the walkie-talkie's push-to-talk channel state. The log lives in the shared app group container (JSON
// lines, appended without file locks so a suspended process never holds one); the analysis turns it into a short,
// copyable report. Pure Foundation, so it is tested with `swift test` and linked by both the app and the NSE.
import PackageDescription

let package = Package(
    name: "PsstCallDiagnostics",
    platforms: [.iOS("18.5"), .macOS(.v14)],
    products: [
        .library(name: "PsstCallDiagnostics", targets: ["PsstCallDiagnostics"])
    ],
    targets: [
        .target(name: "PsstCallDiagnostics"),
        .testTarget(name: "PsstCallDiagnosticsTests", dependencies: ["PsstCallDiagnostics"])
    ]
)
