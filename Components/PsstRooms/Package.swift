// swift-tools-version: 6.0
// PSST (L2-A): psst lab — channels (Kanály) and topics as tabs (Témy).
//
// Pure Foundation + SwiftUI: event/state codecs, the channel ↔ discussion room linking, view models, views and the
// simulator gallery. The app target only adapts the Matrix SDK (rooms, timelines) to the small protocols declared
// here (PsstChannelBackend, PsstChannelCreator, PsstTopicsBackend), so all logic is tested with `swift test`.
import PackageDescription

let package = Package(
    name: "PsstRooms",
    defaultLocalization: "en",
    platforms: [.iOS("18.5"), .macOS(.v14)],
    products: [
        .library(name: "PsstRooms", targets: ["PsstRooms"])
    ],
    dependencies: [
        .package(path: "../PsstLinks")
    ],
    targets: [
        .target(name: "PsstRooms",
                dependencies: [.product(name: "PsstLinks", package: "PsstLinks")],
                resources: [.process("Resources")]),
        .testTarget(name: "PsstRoomsTests", dependencies: ["PsstRooms"])
    ]
)
