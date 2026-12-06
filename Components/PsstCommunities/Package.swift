// swift-tools-version: 6.0
// PSST (R-2701): psst 27.01 — communities (Komunity = Matrix spaces with an announcements channel), the welcome message,
// forwarding a channel post with its source.
//
// Pure Foundation + SwiftUI: codecs, creation / membership / moderation flows over small protocols, view models, views
// and the simulator gallery. The app target adapts the Matrix SDK to the protocols declared here, so all logic is
// tested with `swift test`.
import PackageDescription

let package = Package(
    name: "PsstCommunities",
    defaultLocalization: "en",
    platforms: [.iOS("18.5"), .macOS(.v14)],
    products: [
        .library(name: "PsstCommunities", targets: ["PsstCommunities"])
    ],
    dependencies: [
        .package(path: "../PsstLinks"),
        .package(path: "../PsstRooms")
    ],
    targets: [
        .target(name: "PsstCommunities",
                dependencies: [.product(name: "PsstLinks", package: "PsstLinks"),
                               .product(name: "PsstRooms", package: "PsstRooms")],
                resources: [.process("Resources")]),
        .testTarget(name: "PsstCommunitiesTests", dependencies: ["PsstCommunities"])
    ]
)
