// swift-tools-version: 6.0
// PSST (D111): psst links — builds the shareable https://psst.pro/u/… and https://psst.pro/r/… links and parses every
// link form psst must keep opening (psst.pro incl. the fragment form and www, old permalinks, matrix: URIs, element-style
// web client links). Pure Foundation, no Matrix SDK dependency, so it is tested locally with `swift test`.
import PackageDescription

let package = Package(
    name: "PsstLinks",
    platforms: [.iOS("18.5"), .macOS(.v14)],
    products: [
        .library(name: "PsstLinks", targets: ["PsstLinks"])
    ],
    targets: [
        .target(name: "PsstLinks"),
        .testTarget(name: "PsstLinksTests", dependencies: ["PsstLinks"])
    ]
)
