// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "NetScanner",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ScannerCore"),
        .executableTarget(name: "NetScanner", dependencies: ["ScannerCore"]),
        .testTarget(name: "ScannerCoreTests", dependencies: ["ScannerCore"]),
    ]
)
