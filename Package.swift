// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LinkVideoCore",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "LinkVideoCore", targets: ["LinkVideoCore"])
    ],
    dependencies: [],
    targets: [
        .target(
            name: "LinkVideoCore",
            path: "LinkVideo/Core",
            sources: ["ShareLink.swift", "VideoParser.swift", "MediaValidation.swift", "AlbumSavePolicy.swift"]
        ),
        .testTarget(
            name: "LinkVideoCoreTests",
            dependencies: ["LinkVideoCore"],
            path: "Tests/LinkVideoCoreTests"
        )
    ],
    swiftLanguageVersions: [.v5]
)
