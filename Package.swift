// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Lossless",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Lossless", targets: ["Lossless"]),
        .executable(name: "lossless-probe", targets: ["lossless-probe"]),
    ],
    targets: [
        .target(
            name: "LosslessCore",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
            ]
        ),
        .executableTarget(name: "Lossless", dependencies: ["LosslessCore"]),
        .executableTarget(name: "lossless-probe", dependencies: ["LosslessCore"]),
    ]
)
