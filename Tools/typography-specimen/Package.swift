// swift-tools-version: 6.2
import PackageDescription

/// 排版提案的测量与对比图。只在提案阶段用，不随 uAppKit 发布。
let package = Package(
    name: "typography-specimen",
    platforms: [.macOS(.v26)],
    dependencies: [.package(name: "uAppKit", path: "../..")],
    targets: [
        .executableTarget(name: "specimen", dependencies: [.product(name: "UDesignKit", package: "uAppKit")]),
    ]
)
