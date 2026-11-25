// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SpeechToText",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "SpeechToText",
            path: "Sources/SpeechToText"
        )
    ]
)
