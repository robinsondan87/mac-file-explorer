// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FileExplorer",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CArchive"),
        .target(name: "ExplorerHotKey"),
        .executableTarget(name: "ExplorerLauncher", dependencies: ["ExplorerHotKey"]),
        .executableTarget(name: "Explorer", dependencies: ["CArchive", "ExplorerHotKey"]),
        .testTarget(name: "ExplorerTests", dependencies: ["Explorer", "ExplorerHotKey"])
    ]
)
