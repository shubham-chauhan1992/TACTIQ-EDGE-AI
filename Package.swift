// swift-tools-version:5.10
// TactiQCore: platform-independent engine code (geometry, detection decoding,
// persistence, performance policies). It builds on macOS, iOS and Linux so the
// engine logic can be unit-tested without a device. The iOS app target in
// project.yml depends on this package.
import PackageDescription

var targets: [Target] = [
    .target(
        name: "TactiQCore",
        dependencies: [
            .target(name: "CSQLite", condition: .when(platforms: [.linux]))
        ],
        path: "Sources/TactiQCore"
    ),
    .testTarget(
        name: "TactiQCoreTests",
        dependencies: ["TactiQCore"],
        path: "Tests/TactiQCoreTests"
    ),
    // On Apple platforms SQLite ships with the OS (`import SQLite3`).
    // On Linux we link the system libsqlite3 through this module map.
    .systemLibrary(
        name: "CSQLite",
        path: "Sources/CSQLite",
        providers: [.apt(["libsqlite3-dev"])]
    ),
]

let package = Package(
    name: "TactiQCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TactiQCore", targets: ["TactiQCore"])
    ],
    targets: targets
)
