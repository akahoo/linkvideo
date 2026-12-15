// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DouCunCore",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "DouCunCore", targets: ["DouCunCore"])
    ],
    dependencies: [],
    targets: [
        .target(
            name: "DouCunCore",
            path: "DouCun/Core",
            sources: ["ShareLink.swift", "VideoParser.swift", "MediaValidation.swift", "AlbumSavePolicy.swift", "RecentSaves.swift", "ImageAudio.swift", "PendingAlbumSave.swift", "SaveDiagnostics.swift", "FailureLog.swift", "ShareInbox.swift"]
        ),
        .testTarget(
            name: "DouCunCoreTests",
            dependencies: ["DouCunCore"],
            path: "Tests/DouCunCoreTests"
        )
    ],
    swiftLanguageVersions: [.v5]
)
