// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AniChillKit",
    platforms: [.iOS(.v17), .macOS(.v14), .tvOS(.v17)],
    products: [
        .library(name: "SourceEngine", targets: ["SourceEngine"]),
        .library(name: "MediaCore", targets: ["MediaCore"]),
        .library(name: "LibraryCore", targets: ["LibraryCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.19")
    ],
    targets: [
        // Module repositories, packages, permissions and the JavaScript host.
        .target(
            name: "SourceEngine",
            dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")],
            resources: [.copy("Resources/prelude.js")]
        ),
        // Stream choice, HLS inspection, subtitles, stall recovery and downloads.
        .target(name: "MediaCore"),
        // AniList metadata, title matching and the on-device database.
        .target(name: "LibraryCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(
            name: "SourceEngineTests",
            dependencies: ["SourceEngine", .product(name: "ZIPFoundation", package: "ZIPFoundation")]
        ),
        .testTarget(name: "MediaCoreTests", dependencies: ["MediaCore"]),
        .testTarget(name: "LibraryCoreTests", dependencies: ["LibraryCore"])
    ]
)
