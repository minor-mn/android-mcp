// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "android-emulator-mcp",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "android-emulator-mcp",
            path: "Sources/android-emulator-mcp"
        )
    ]
)
