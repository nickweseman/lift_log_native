// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LiftLogCore",
    platforms: [.iOS(.v18), .watchOS(.v11), .macOS(.v15)],
    products: [.library(name: "LiftLogCore", targets: ["LiftLogCore"])],
    targets: [
        .target(name: "LiftLogCore"),
        .testTarget(name: "LiftLogCoreTests", dependencies: ["LiftLogCore"]),
    ]
)
