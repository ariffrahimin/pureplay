// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PurePlay",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PurePlay", targets: ["PurePlay"]),
        .executable(name: "pureplay-probe", targets: ["pureplay-probe"]),
    ],
    targets: [
        .target(
            name: "PurePlayCore",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Security"),
                .linkedFramework("Network"),
            ]
        ),
        .executableTarget(name: "PurePlay", dependencies: ["PurePlayCore"]),
        .executableTarget(name: "pureplay-probe", dependencies: ["PurePlayCore"]),
    ]
)
