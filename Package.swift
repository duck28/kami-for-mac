// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Kami",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Kami", targets: ["Kami"]),
        .library(name: "KamiCore", targets: ["KamiCore"])
    ],
    targets: [
        .target(name: "KamiCore", swiftSettings: [.enableUpcomingFeature("BareSlashRegexLiterals")]),
        .executableTarget(name: "Kami", dependencies: ["KamiCore"]),
        .testTarget(name: "KamiCoreTests", dependencies: ["KamiCore"])
    ],
    swiftLanguageModes: [.v5]
)
