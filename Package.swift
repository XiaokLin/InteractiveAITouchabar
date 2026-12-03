// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "InteractiveAITouchabar",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "InteractiveAITouchabar", targets: ["InteractiveAITouchabar"])],
    targets: [
        .executableTarget(name: "InteractiveAITouchabar"),
        .testTarget(name: "InteractiveAITouchabarTests", dependencies: ["InteractiveAITouchabar"])
    ]
)
