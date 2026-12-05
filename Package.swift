// swift-tools-version: 6.0
import PackageDescription

// swift-tools 6.0 下 Swift 6 语言模式已是默认，无需逐 target 声明。
let package = Package(
    name: "AirScope",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AirScopeKit", targets: ["AirScopeKit"]),
        .executable(name: "airscope-probe", targets: ["airscope-probe"]),
        .executable(name: "AirScopeApp", targets: ["AirScopeApp"]),
    ],
    targets: [
        .target(name: "AirScopeKit"),
        .executableTarget(
            name: "airscope-probe",
            dependencies: ["AirScopeKit"]
        ),
        .executableTarget(
            name: "AirScopeApp",
            dependencies: ["AirScopeKit"],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "AirScopeKitTests",
            dependencies: ["AirScopeKit"]
        ),
    ]
)
