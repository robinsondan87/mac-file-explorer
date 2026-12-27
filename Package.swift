// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FileExplorer",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CArchive"),
        .executableTarget(name: "Explorer", dependencies: ["CArchive"]),
        .testTarget(name: "ExplorerTests", dependencies: ["Explorer"])
    ]
)
