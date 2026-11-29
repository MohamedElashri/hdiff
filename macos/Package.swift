// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "HDiffMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "HDiffMac", targets: ["HDiffMac"]),
        .executable(name: "hdelta", targets: ["HDiffCLI"]),
        .executable(name: "HDiffCompanion", targets: ["HDiffCompanion"]),
    ],
    dependencies: [.package(path: "../shared-swift")],
    targets: [
        .systemLibrary(name: "HDiffCore"),
        .target(name: "HDiffIntake"),
        .executableTarget(name: "HDiffMac", dependencies: [
            "HDiffCore", "HDiffIntake", .product(name: "HDiffTextSupport", package: "shared-swift"),
            .product(name: "HDiffReleaseSupport", package: "shared-swift"),
        ]),
        .executableTarget(name: "HDiffCLI", dependencies: ["HDiffIntake"]),
        .executableTarget(name: "HDiffCompanion", dependencies: ["HDiffIntake"]),
        .testTarget(name: "HDiffMacTests", dependencies: ["HDiffMac", "HDiffCLI", "HDiffIntake"]),
    ]
)
