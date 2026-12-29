// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SpeechRelay",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "SpeechRelay"),
        .executableTarget(name: "Receiver", path: "Tools", exclude: ["Receiver.plist"]),
        .testTarget(name: "SpeechRelayTests", dependencies: ["SpeechRelay", "Receiver"])
    ]
)
