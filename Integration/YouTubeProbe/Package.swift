// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "YouTubeProbe", platforms: [.macOS(.v14)], dependencies: [
    .package(path: "../../Vendor/YouTubeKit")
], targets: [.executableTarget(name: "Probe", dependencies: [.product(name: "YouTubeKit", package: "YouTubeKit")])])
