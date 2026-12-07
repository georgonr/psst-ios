// swift-tools-version: 6.0
// PSST (R-2701 F): psst 27.01 — Vysielačka (walkie-talkie / push-to-talk) in groups and channels.
//
// Pure Foundation + SwiftUI: the parent / PTT room / floor codecs, the PTT room createRoom body, the psst-wake server
// requests, the floor control state machine, the registry of hidden PTT rooms, the enable / join flows over a small
// backend protocol, the tones, the bar and the admin toggle. The app target adapts the Matrix SDK, Element Call and
// Apple's PushToTalk framework to what is declared here, so all logic is tested with `swift test`.
import PackageDescription

let package = Package(
    name: "PsstPTT",
    defaultLocalization: "en",
    platforms: [.iOS("18.5"), .macOS(.v14)],
    products: [
        .library(name: "PsstPTT", targets: ["PsstPTT"])
    ],
    dependencies: [
        .package(path: "../PsstRooms")
    ],
    targets: [
        .target(name: "PsstPTT",
                dependencies: [.product(name: "PsstRooms", package: "PsstRooms")],
                resources: [.process("Resources")]),
        .testTarget(name: "PsstPTTTests", dependencies: ["PsstPTT"])
    ]
)
