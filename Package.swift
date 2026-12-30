// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SpeechRelay",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: ["TTS"])
    ],
    targets: [
        .executableTarget(name: "SpeechRelay", dependencies: ["FluidAudio"]),
        .executableTarget(name: "Receiver", path: "Tools", exclude: ["Receiver.plist"]),
        .testTarget(name: "SpeechRelayTests", dependencies: ["SpeechRelay", "Receiver"])
    ]
)
