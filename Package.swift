// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Fanny",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Fanny",
            path: "Sources/Fanny",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "fanny-smc",
            path: "Sources/FannySMC",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        )
    ]
)
