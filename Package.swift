// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "ChopShopCore", platforms: [.macOS(.v14)], products: [.library(name: "ChopShopCore", targets: ["ChopShopCore"])], targets: [
    .target(name: "ChopShopCore", path: "ChopShop", exclude: ["ContentView.swift", "MyApp.swift", "Assets.xcassets", "Resources", "Models/Workspace.swift", "Views", "Services/YouTubeServices.swift", "Services/StemDeviceCheck.swift", "Audio/SamplerEngine.swift", "Audio/TrackPlayer.swift"], sources: ["Audio/TrackEffects.swift", "Audio/AudioMath.swift", "Audio/AudioFiles.swift", "Audio/AudioRenderService.swift", "Models/Project.swift", "Audio/Demucs/StemDSP.swift", "Audio/Demucs/OverlapAdd.swift", "Audio/Demucs/DemucsCore.swift", "Audio/Demucs/StemDiagnostics.swift", "Services/StemSeparationService.swift"]),
    .testTarget(name: "ChopShopCoreTests", dependencies: ["ChopShopCore"], path: "Tests/ChopShopCoreTests")
])
