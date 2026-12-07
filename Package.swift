// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CueCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "CueCore", targets: ["CueCore"])],
    targets: [
        .target(name: "CueCore", path: "Core"),
        .testTarget(name: "CueCoreTests", dependencies: ["CueCore"], path: "Tests/CueCoreTests")
    ],
    swiftLanguageVersions: [.v5]
)
