// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "YouTubeKit",
    platforms: [.macOS(.v12), .iOS(.v15)],
    products: [.library(name: "YouTubeKit", targets: ["YouTubeKit"])],
    targets: [
        .target(name: "YouTubeKit", resources: [.process("Resources")]),
        .testTarget(name: "YouTubeKitTests", dependencies: ["YouTubeKit"])
    ]
)
