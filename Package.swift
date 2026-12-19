// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "AniChillCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "AniChillCore", targets: ["AniChillCore"])],
    targets: [.target(name: "AniChillCore"), .testTarget(name: "AniChillCoreTests", dependencies: ["AniChillCore"])]
)
