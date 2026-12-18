// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "Slipstream", platforms: [.macOS(.v14)],
    products: [.executable(name: "Slipstream", targets: ["Slipstream"])],
    targets: [
        .target(name: "SlipstreamCore"),
        .executableTarget(name: "Slipstream", dependencies: ["SlipstreamCore"]),
        .testTarget(name: "SlipstreamCoreTests", dependencies: ["SlipstreamCore"])
    ]
)
