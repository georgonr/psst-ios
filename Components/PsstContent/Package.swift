// swift-tools-version: 6.0
// PSST (L2c): psst lab — content features in the timeline and composer:
//   • round video messages (front camera, press and hold, ≤ 60 s, square 384×384 H.264/AAC MP4, sent as a standard
//     encrypted m.video with MSC4546 `circle` + `eu.macet.psst.round_video`),
//   • trimming a recorded voice message before sending,
//   • checklists (m.text with a readable body + `eu.macet.psst.checklist`, ticks and additions as reactions).
// Models, codecs, encoders and SwiftUI views live here so they compile and are tested on macOS with `swift test`;
// the app target only wires them in (see the L2c report).
import PackageDescription

let package = Package(
    name: "PsstContent",
    defaultLocalization: "en",
    platforms: [.iOS("18.5"), .macOS(.v14)],
    products: [
        .library(name: "PsstContent", targets: ["PsstContent"])
    ],
    targets: [
        .target(name: "PsstContent", resources: [.process("Resources")]),
        .testTarget(name: "PsstContentTests", dependencies: ["PsstContent"])
    ],
    swiftLanguageModes: [.v5]
)
