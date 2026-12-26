// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Peekalong",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PeekalongCore"),
        .target(name: "PeekalongMedia", dependencies: ["PeekalongCore"]),
        .executableTarget(name: "Peekalong", dependencies: ["PeekalongCore", "PeekalongMedia"]),
        .executableTarget(name: "peekalong-cli", dependencies: ["PeekalongCore", "PeekalongMedia"]),
        .testTarget(name: "PeekalongCoreTests", dependencies: ["PeekalongCore"]),
        .testTarget(name: "PeekalongMediaTests", dependencies: ["PeekalongMedia"]),
    ],
    swiftLanguageModes: [.v5]
)
