// swift-tools-version: 6.0
// PSST (LORA-CORE): psst LoRa over psstCore radios — the MeshCore companion protocol over Bluetooth LE.
// Spec: lora-work/SPEC.md (shared with Android, formats byte for byte). Radio ground truth: the psstCore firmware
// (fork of MeshCore v1.19.0), examples/companion_radio/MyMesh.cpp.
//
// Modules
//   PsstCoreKit  Foundation only (+ Combine for the session): frame codec, client (request queue, handshake, pushes),
//                Slovak preset, battery, channels (public / #hashtag / private, slot choice), the Matrix card and
//                channel events and their acceptance rules, routing, local storage per account, migration from
//                Meshtastic, texts. Everything is tested with `swift test` on the Mac.
//   PsstCoreUI   CoreBluetooth transport (Nordic UART service) and the SwiftUI views (LoRa tab, room section,
//                composer bar, migration alert). The app target only adapts the Matrix SDK to PsstCoreMatrixBridge.
import PackageDescription

let package = Package(
    name: "PsstCore",
    defaultLocalization: "en",
    platforms: [.iOS("18.5"), .macOS(.v14)],
    products: [
        .library(name: "PsstCoreKit", targets: ["PsstCoreKit"]),
        .library(name: "PsstCoreUI", targets: ["PsstCoreUI"])
    ],
    dependencies: [
        // PSST (LORA-UI): only for the PsstCoreUISnapshotTests target (renders the LoRa screens to PNG on the iOS
        // simulator). Same exact version as the app (project.yml), or the app's package graph cannot resolve.
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7")
    ],
    targets: [
        .target(name: "PsstCoreKit", resources: [.process("Resources")]),
        .target(name: "PsstCoreUI", dependencies: ["PsstCoreKit"]),
        .testTarget(name: "PsstCoreKitTests", dependencies: ["PsstCoreKit", "PsstCoreUI"]),
        .testTarget(name: "PsstCoreUISnapshotTests", dependencies: [
            "PsstCoreKit",
            "PsstCoreUI",
            // iOS only: SnapshotTesting needs XCTest, which `swift test` with the Command Line Tools on the Mac lacks.
            .product(name: "SnapshotTesting", package: "swift-snapshot-testing", condition: .when(platforms: [.iOS]))
        ])
    ]
)
