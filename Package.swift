// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LooseEnds",
    platforms: [.macOS(.v14)],
    products: [.library(name: "LooseEndsCore", targets: ["LooseEndsCore"])],
    targets: [
        .target(name: "LooseEndsCore", path: "Sources/LooseEndsCore"),
        .executableTarget(name: "loose-ends-cli", dependencies: ["LooseEndsCore"], path: "Sources/loose-ends-cli"),
        .executableTarget(name: "LooseEnds", dependencies: ["LooseEndsCore"], path: "Sources/LooseEnds"),
        .testTarget(name: "LooseEndsTests", dependencies: ["LooseEnds", "LooseEndsCore"], path: "Tests/LooseEndsTests"),
        .testTarget(name: "LooseEndsCoreTests", dependencies: ["LooseEndsCore"], path: "Tests/LooseEndsCoreTests"),
    ]
)
