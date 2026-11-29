// swift-tools-version: 6.0
// PSST (L2-D): psst lab tools — scheduled / repeating messages (on the device in encrypted rooms, MSC4140 delayed
// events on the server in unencrypted rooms), GIFs from Wikimedia Commons through the psst server proxy, and local
// full-text search (SQLite FTS5, stored only on the phone) over decrypted messages with filters.
// Pure Foundation / SwiftUI / ImageIO / SQLite3, no Matrix SDK dependency, so everything is tested with `swift test`.
import PackageDescription

let package = Package(
    name: "PsstTools",
    defaultLocalization: "en",
    platforms: [.iOS("18.5"), .macOS(.v14)],
    products: [
        .library(name: "PsstTools", targets: ["PsstTools"])
    ],
    targets: [
        .target(name: "PsstTools",
                resources: [.process("Resources")],
                linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "PsstToolsTests", dependencies: ["PsstTools"])
    ]
)
