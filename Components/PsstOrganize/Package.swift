// swift-tools-version: 6.0
// PSST (L2-B): psst lab — chat organisation: folders (Priečinky), saved messages (Uložené) and the
// no-forwarding room setting (Zákaz preposielania). Models, rules, codecs, view models and SwiftUI views live here
// (compiled and tested on macOS with `swift test`); the app target only has thin glue to the Matrix Rust SDK.
//
// Matrix data
//   account data  eu.macet.psst.folders          {"version":1,"folders":[…]} — room IDs and rules only
//   account data  eu.macet.psst.saved_messages   {"version":1,"room_id":"!…","created_ts":…}
//   room state    eu.macet.psst.no_forward       {"enabled":true|false}
import PackageDescription

let package = Package(
    name: "PsstOrganize",
    defaultLocalization: "en",
    platforms: [.iOS("18.5"), .macOS(.v14)],
    products: [
        .library(name: "PsstOrganize", targets: ["PsstOrganize"])
    ],
    targets: [
        .target(name: "PsstOrganize", resources: [.process("Resources")]),
        .testTarget(name: "PsstOrganizeTests", dependencies: ["PsstOrganize"])
    ]
)
