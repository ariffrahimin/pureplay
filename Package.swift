// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PurePlay",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PurePlay", targets: ["PurePlay"]),
        .executable(name: "pureplay-probe", targets: ["pureplay-probe"]),
    ],
    dependencies: [
        // In-app updates. Pinned to a minor version so release notes in Markdown keep working.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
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
        .executableTarget(
            name: "PurePlay",
            dependencies: ["PurePlayCore", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .executableTarget(name: "pureplay-probe", dependencies: ["PurePlayCore"]),
    ]
)
