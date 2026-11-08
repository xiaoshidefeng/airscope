// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AirScope",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AirScopeKit", targets: ["AirScopeKit"]),
        .executable(name: "airscope-probe", targets: ["airscope-probe"]),
        .executable(name: "AirScopeApp", targets: ["AirScopeApp"]),
    ],
    targets: [
        .target(
            name: "AirScopeKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "airscope-probe",
            dependencies: ["AirScopeKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "AirScopeApp",
            dependencies: ["AirScopeKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "AirScopeKitTests",
            dependencies: ["AirScopeKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
