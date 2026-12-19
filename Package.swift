// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "AniChillCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "AniChillCore", targets: ["AniChillCore"])],
    dependencies: [.package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.19")],
    targets: [
        .target(name: "AniChillCore", dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")]),
        .testTarget(name: "AniChillCoreTests", dependencies: ["AniChillCore", .product(name: "ZIPFoundation", package: "ZIPFoundation")])
    ]
)
