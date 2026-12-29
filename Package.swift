// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SpeechRelay",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "SpeechRelay"),
        .testTarget(name: "SpeechRelayTests", dependencies: ["SpeechRelay"])
    ]
)
