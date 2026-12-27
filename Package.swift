// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FileExplorer",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Explorer"),
        .testTarget(name: "ExplorerTests", dependencies: ["Explorer"])
    ]
)
