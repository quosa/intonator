// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "IntonationCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "IntonationCore", targets: ["IntonationCore"]),
    ],
    targets: [
        .target(name: "IntonationCore"),
        .testTarget(name: "IntonationCoreTests", dependencies: ["IntonationCore"],
                    resources: [.copy("Fixtures")]),
    ]
)
