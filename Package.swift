// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "HerdrIsland",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "HerdrIsland", path: "Sources/HerdrIsland")
    ]
)
