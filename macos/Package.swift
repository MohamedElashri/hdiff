// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "HDiffMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "HDiffMac", targets: ["HDiffMac"]),
        .executable(name: "hdiffctl", targets: ["HDiffCLI"]),
        .executable(name: "HDiffCompanion", targets: ["HDiffCompanion"]),
    ],
    targets: [
        .systemLibrary(name: "HDiffCore"),
        .target(name: "HDiffIntake"),
        .executableTarget(name: "HDiffMac", dependencies: ["HDiffCore", "HDiffIntake"]),
        .executableTarget(name: "HDiffCLI", dependencies: ["HDiffIntake"]),
        .executableTarget(name: "HDiffCompanion", dependencies: ["HDiffIntake"]),
        .testTarget(name: "HDiffMacTests", dependencies: ["HDiffMac", "HDiffCLI", "HDiffIntake"]),
    ]
)
