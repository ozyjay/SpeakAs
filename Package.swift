// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SpeakAs",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "SpeakAs"),
        .testTarget(name: "SpeakAsTests", dependencies: ["SpeakAs"]),
    ],
    swiftLanguageModes: [.v5]
)
