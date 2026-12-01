// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "AIMeter",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "AIMeter",
            path: "Sources/AIMeter",
            linkerSettings: [.linkedLibrary("sqlite3")]
        )
    ]
)
