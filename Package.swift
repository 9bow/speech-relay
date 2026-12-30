// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SpeechRelay",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/soniqo/speech-swift.git", revision: "6c4f029837462f0277d71b5258d6a47c54a62c88"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: ["TTS"]),
        .package(url: "https://github.com/9bow/OST.git", exact: "0.3.9")
    ],
    targets: [
        .executableTarget(name: "SpeechRelay", dependencies: [
            "FluidAudio",
            .product(name: "CosyVoiceTTS", package: "speech-swift"),
            .product(name: "OSTCore", package: "OST"),
            .product(name: "OSTDownloader", package: "OST"),
            .product(name: "OSTMLX", package: "OST")
        ]),
        .executableTarget(name: "Receiver", path: "Tools", exclude: ["Receiver.plist"]),
        .testTarget(name: "SpeechRelayTests", dependencies: ["SpeechRelay", "Receiver"])
    ]
)
